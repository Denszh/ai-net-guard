import Darwin
import Foundation

struct CLIExecutionResult {
    let exitCode: Int32
    let output: String
}

struct CLIAuditPayload {
    let settings: AppSettings
    let health: TunnelHealth
    let snapshots: [AppNetworkSnapshot]
    let claudeProbe: ExitProbeResult?
    let report: HealthAuditReport
}

enum CLIRunner {
    static let version = "1.3.18"

    private static let handledCommands: Set<String> = [
        "help", "-h", "--help",
        "version", "-v", "--version",
        "tui", "watch",
        "setup", "status", "audit", "fix", "app", "rules", "verify", "nodes", "shadowrocket", "dry-run", "update",
        "install-cli", "mcp-config", "mcp",
        "--self-test", "--dump-snapshot", "--bench-sessions"
    ]

    static func shouldHandle(arguments: [String]) -> Bool {
        guard !arguments.isEmpty else { return false }
        if arguments.count == 1 {
            return URL(fileURLWithPath: arguments[0]).lastPathComponent == "ai-netguard"
        }
        let arg1 = arguments[1]
        if arg1.hasPrefix("-psn_") || arg1.hasPrefix("-NS") || arg1.hasPrefix("-Apple") {
            return false
        }
        if handledCommands.contains(arg1) {
            return true
        }
        if (arg1 == "--color" || arg1 == "--no-color")
            && URL(fileURLWithPath: arguments[0]).lastPathComponent == "ai-netguard" {
            return true
        }
        return false
    }

    static func run(arguments: [String]) -> Int32 {
        let style = TerminalStyle.auto(arguments: arguments)
        if arguments.count == 1 || (arguments.count >= 2 && (arguments[1] == "--color" || arguments[1] == "--no-color")) {
            return InteractiveTUI.run(initialTab: .overview, arguments: arguments)
        }

        let cmd = arguments[1]
        let subArgs = Array(arguments.dropFirst(2))

        switch cmd {
        case "--self-test":
            let patchOk = PatchNoResolveCheck.run()
            return (SelfTest.runAllTests() && patchOk) ? 0 : 1
        case "--dump-snapshot":
            SelfTest.runLiveSnapshotDump()
            return 0
        case "--bench-sessions":
            return SelfTest.runSessionScanBenchmark(roots: subArgs) ? 0 : 1
        case "help", "-h", "--help":
            print(helpText(style: style))
            return 0
        case "version", "-v", "--version":
            print("AINetGuard \(version)")
            return 0
        case "tui", "watch":
            let tabArg = value(after: "--tab", in: subArgs)?.lowercased()
            let initialTab: InteractiveTUI.Tab
            switch tabArg {
            case "audit": initialTab = .audit
            case "rules": initialTab = .rules
            case "dry-run", "dryrun": initialTab = .dryRun
            default: initialTab = .overview
            }
            return InteractiveTUI.run(initialTab: initialTab, arguments: arguments)
        case "mcp":
            return runMCPSubcommand(args: subArgs, style: style)
        case "install-cli":
            let customDir = value(after: "--dir", in: subArgs).map {
                URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
            }
            let res = customDir.map { AgentPromptBuilder.installCLI(dir: $0) } ?? AgentPromptBuilder.installCLI()
            switch res {
            case .success(let msg):
                print("  " + style.green("✓ \(msg)"))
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
            let out = statusOutput(asJSON: asJSON, probeExit: !noProbe, style: style)
            print(out)
            return 0
        case "audit":
            if subArgs.contains("--fix") {
                let res = runInteractiveAuditFix(args: subArgs, style: style)
                if !res.output.isEmpty {
                    print(res.output)
                }
                return res.exitCode
            }
            let asJSON = subArgs.contains("--json")
            let noProbe = subArgs.contains("--no-probe")
            let (out, passedAll) = auditOutput(asJSON: asJSON, probeExit: !noProbe, style: style)
            print(out)
            return passedAll ? 0 : 2
        case "fix":
            let res = runFixCommand(args: subArgs, style: style)
            print(res.output)
            return res.exitCode
        case "setup":
            let res = runSetupCommand(args: subArgs, style: style)
            print(res.output)
            return res.exitCode
        case "app":
            let res = runAppCommand(args: subArgs, style: style)
            print(res.output)
            return res.exitCode
        case "rules":
            let res = runRulesCommand(args: subArgs, style: style)
            print(res.output)
            return res.exitCode
        case "verify":
            let res = runVerifyCommand(args: subArgs, style: style)
            print(res.output)
            return res.exitCode
        case "nodes":
            let res = runNodesCommand(args: subArgs, style: style)
            print(res.output)
            return res.exitCode
        case "shadowrocket":
            let res = runShadowrocketCommand(args: subArgs, style: style)
            print(res.output)
            return res.exitCode
        case "dry-run":
            let asJSON = subArgs.contains("--json")
            let res = dryRunOutput(asJSON: asJSON, style: style)
            print(res.output)
            return res.exitCode
        case "update":
            let res = runUpdateCommand(args: subArgs, style: style)
            print(res.output)
            return res.exitCode
        default:
            fputs("未知命令: \(cmd)\n", stderr)
            print(helpText(style: style))
            return 1
        }
    }

    // MARK: - Snapshot & Audit Collection

    static func collectAuditPayload(probeExit: Bool, cachedProbe: ExitProbeResult? = nil) -> CLIAuditPayload {
        let settings = ConfigStore.load()
        let health = SystemCollectors.collectTunnelHealth(settings: settings)
        let (pidToAppId, pidToName) = SystemCollectors.collectProcessMap(apps: settings.monitoredApps)
        var customProxyByApp: [String: (host: String, port: Int)] = [:]
        for app in settings.monitoredApps where app.enabled && app.hasCustomProxy {
            customProxyByApp[app.id] = app.resolvedProxy(globalHost: health.detectedProxyHost, globalPort: health.detectedProxyPort)
        }
        let connsByApp = SystemCollectors.collectConnections(
            pidToAppId: pidToAppId,
            pidToName: pidToName,
            proxyHost: health.detectedProxyHost,
            proxyPort: health.detectedProxyPort,
            tunnelHealth: health,
            customProxyByApp: customProxyByApp
        )

        var pidsByApp: [String: [Int32]] = [:]
        for (pid, appId) in pidToAppId {
            pidsByApp[appId, default: []].append(pid)
        }

        var claudeProbe: ExitProbeResult? = cachedProbe
        var webRTCProbe: WebRTCProbeResult? = nil
        var dnsLeakProbe: DNSLeakProbeResult? = nil
        var exitIPQuality: ExitIPQuality? = nil
        var probesByKey: [String: ExitProbeResult] = [:]
        let isPureTun = !health.proxyPortOpen && health.shadowrocketTunnelUp
        let hasChannel = health.proxyPortOpen || health.shadowrocketTunnelUp
        if probeExit && hasChannel {
            let pHost = isPureTun ? "" : health.detectedProxyHost
            let pPort = isPureTun ? 0 : health.detectedProxyPort
            let claudeURL = "https://claude.ai/cdn-cgi/trace"
            let cProbe = SystemCollectors.probeExitIP(
                targetName: "Claude",
                url: claudeURL,
                proxyHost: pHost,
                proxyPort: pPort,
                expectedIP: settings.expectedExitIP,
                expectedCountry: settings.expectedExitCountry
            )
            claudeProbe = cProbe
            probesByKey["\(health.detectedProxyHost):\(health.detectedProxyPort)|\(claudeURL)"] = cProbe

            for cfg in settings.monitoredApps where cfg.enabled {
                let trimmed = cfg.probeURL.trimmingCharacters(in: .whitespacesAndNewlines)
                let hasCustomProbe = !trimmed.isEmpty && trimmed != "https://1.1.1.1/cdn-cgi/trace"
                guard cfg.hasGeoFenceRule || cfg.freezeOnExitIPChange || cfg.hasCustomProxy || !cfg.customPolicyName.isEmpty || hasCustomProbe else { continue }
                let rawURL = trimmed.isEmpty ? "https://1.1.1.1/cdn-cgi/trace" : trimmed
                let url = rawURL.contains("://") ? rawURL : "https://\(rawURL)"
                let resolved = cfg.resolvedProxy(globalHost: health.detectedProxyHost, globalPort: health.detectedProxyPort)
                let key = "\(resolved.host):\(resolved.port)|\(url)"
                if probesByKey[key] == nil {
                    probesByKey[key] = SystemCollectors.probeExitIP(
                        targetName: cfg.name,
                        url: url,
                        proxyHost: resolved.host,
                        proxyPort: resolved.port,
                        expectedIP: nil,
                        expectedCountry: nil
                    )
                }
            }

            var knownIPs = Set(probesByKey.values.compactMap(\.ip).filter { !$0.isEmpty })
            if !settings.expectedExitIP.isEmpty { knownIPs.insert(settings.expectedExitIP) }
            webRTCProbe = SystemCollectors.probeWebRTCLeak(knownProxyExitIPs: knownIPs)
            dnsLeakProbe = SystemCollectors.probeDNSLeak(proxyHost: pHost, proxyPort: pPort, exitCountry: cProbe.country)
            exitIPQuality = SystemCollectors.probeExitIPQuality(proxyHost: pHost, proxyPort: pPort)
        }

        var snapshots: [AppNetworkSnapshot] = []
        for cfg in settings.monitoredApps where cfg.enabled {
            let pids = (pidsByApp[cfg.id] ?? []).sorted()
            let allRecords = connsByApp[cfg.id] ?? []
            let nonIPC = allRecords.filter { $0.routeKind != .localIPC }
                .sorted { $0.routeKind.priorityRank > $1.routeKind.priorityRank }
            let ipc = allRecords.filter { $0.routeKind == .localIPC }
            let hasDirectLeak = nonIPC.contains { $0.routeKind == .directLeak }
            let tunWarnings = AppNetworkSnapshot.computeTunnelWarnings(
                requireExplicitProxy: cfg.requireExplicitProxy,
                proxyPortOpen: health.proxyPortOpen,
                hasDirectLeak: hasDirectLeak,
                connections: nonIPC
            )
            let hasTunWarning = tunWarnings.tunOnly
            let hasPartialTunWarning = tunWarnings.partialTun

            let trimmedURL = cfg.probeURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawProbeURL = trimmedURL.isEmpty ? "https://1.1.1.1/cdn-cgi/trace" : trimmedURL
            let normalizedURL = rawProbeURL.contains("://") ? rawProbeURL : "https://\(rawProbeURL)"
            let resolved = cfg.resolvedProxy(globalHost: health.detectedProxyHost, globalPort: health.detectedProxyPort)
            let appProbe = probesByKey["\(resolved.host):\(resolved.port)|\(normalizedURL)"] ?? (cfg.hasCustomProxy ? nil : claudeProbe)

            let geoViolation: String? = (cfg.hasGeoFenceRule && cfg.probeReflectsAppExit)
                ? NetworkClassifier.evaluateGeoFence(
                    expectedCountries: cfg.expectedCountries,
                    expectedIPPrefix: cfg.expectedIPPrefix,
                    actualIP: appProbe?.ip,
                    actualCountry: appProbe?.country
                )
                : nil

            let effectiveExpectedIP = cfg.hasCustomProxy ? "" : settings.expectedExitIP
            let exitIPDrift: String? = cfg.freezeOnExitIPChange
                ? NetworkClassifier.evaluateExitIPDrift(
                    expectedExitIP: effectiveExpectedIP,
                    lastStableIP: nil,
                    actualIP: appProbe?.ip,
                    actualCountry: appProbe?.country,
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
                hasPartialTunnelWarning: hasPartialTunWarning,
                isFrozen: false,
                appExitProbe: appProbe,
                geoViolationMessage: geoViolation,
                exitIPDriftMessage: exitIPDrift
            ))
        }

        let report = HealthAuditEngine.runAudit(
            settings: settings,
            tunnelHealth: health,
            snapshots: snapshots,
            claudeProbe: claudeProbe,
            webRTCProbe: webRTCProbe,
            dnsLeakProbe: dnsLeakProbe,
            exitIPQuality: exitIPQuality
        )
        return CLIAuditPayload(
            settings: settings,
            health: health,
            snapshots: snapshots,
            claudeProbe: claudeProbe,
            report: report
        )
    }

    // MARK: - Status Output

    static func statusOutput(
        asJSON: Bool,
        probeExit: Bool,
        style: TerminalStyle = .auto()
    ) -> String {
        let payload = collectAuditPayload(probeExit: probeExit)
        if asJSON {
            return statusJSON(payload: payload)
        }

        let overall = overallStatus(for: payload)
        let proxyDesc = payload.health.proxyPortOpen
            ? style.green("● \(payload.health.detectedProxyHost):\(payload.health.detectedProxyPort)") + " " + style.dim("(\(payload.health.detectedProxySource))")
            : style.red("✖ 离线 (\(payload.health.detectedProxyHost):\(payload.health.detectedProxyPort))")
        let tunDesc = payload.health.activeTunnels.isEmpty
            ? style.amber("○ 无 TUN")
            : style.brand(payload.health.activeTunnels.map { "\($0.label):\($0.interface)" }.joined(separator: ", "))

        let exitDesc: String
        if let p = payload.claudeProbe, let ip = p.ip, !ip.isEmpty {
            let loc = [p.country, p.colo].compactMap { $0 }.joined(separator: "/")
            let lat = p.latencyMs.map { "\($0)ms" } ?? "-"
            let matchStr = p.matchesExpected == false ? style.red(" (偏离基准 ✖)") : (p.matchesExpected == true ? style.green(" ✓") : "")
            exitDesc = style.green("● \(ip)") + " \(loc) \(lat)\(matchStr)"
        } else if !payload.health.proxyPortOpen {
            exitDesc = style.dim("─ 未探测 (代理离线)")
        } else {
            exitDesc = style.dim("─ 未探测")
        }

        let protectDesc = (payload.settings.killSwitchEnabled
            ? style.green("● \(payload.settings.killSwitchAction.shortLabel)")
            : style.amber("○ 断网保护关"))
            + style.dim(" · ")
            + (payload.health.claudeSettingsBound ? style.green("CLI 已死绑") : style.amber("CLI 未死绑"))

        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"

        let summaryCard = TerminalUI.renderCard(
            title: "AI NetGuard v\(version) 实时状态",
            rightBadge: style.statusBadge(for: overall) + style.dim(" · \(df.string(from: Date()))"),
            lines: [
                "\(style.dim("代理通道"))  \(proxyDesc)",
                "\(style.dim("活动隧道"))  \(tunDesc)",
                "\(style.dim("当前出口"))  \(exitDesc)    \(style.dim("防护"))  \(protectDesc)"
            ],
            width: style.cardWidth,
            tone: overall == .leak ? .red : (overall == .warning ? .amber : .brand),
            style: style
        )

        let columns: [TerminalUI.TableColumn] = [
            .init("应用"),
            .init("运行状态"),
            .init("路由通道"),
            .init("代理 / 节点"),
            .init("风控策略"),
            .init("连接数", rightAligned: true)
        ]

        let rows: [[String]] = payload.snapshots.map { snap in
            let stateCell = snap.isRunning
                ? style.green("● \(snap.pids.count) pid")
                : style.dim("○ 未运行")

            let routeCell: String
            if let drift = snap.exitIPDriftMessage, !drift.isEmpty {
                routeCell = style.boldRed("✖ IP漂移!")
            } else if snap.hasPartialTunnelWarning {
                routeCell = style.amber("⚠ 部分TUN")
            } else if snap.hasTunnelOnlyWarning {
                routeCell = style.amber("⚠ 仅TUN")
            } else {
                routeCell = style.routeBadge(snap.primaryRoute)
            }

            let proxyCell: String
            if snap.config.hasCustomProxy {
                let resolved = snap.config.resolvedProxy(
                    globalHost: payload.health.detectedProxyHost,
                    globalPort: payload.health.detectedProxyPort
                )
                let pol = snap.config.customPolicyName.isEmpty ? "" : " (\(snap.config.customPolicyName))"
                proxyCell = style.brand(":\(resolved.port)\(pol)")
            } else if !snap.config.customPolicyName.isEmpty {
                proxyCell = style.dim("全局") + style.brand(" (\(snap.config.customPolicyName))")
            } else {
                proxyCell = style.dim("跟随全局")
            }

            let riskCell = formatRiskPolicy(snap.config, style: style)
            let connCell = snap.hasDirectLeak
                ? style.boldRed("\(snap.connections.count)!")
                : "\(snap.connections.count)"
            return [snap.config.name, stateCell, routeCell, proxyCell, riskCell, connCell]
        }

        let table = TerminalUI.renderTable(columns: columns, rows: rows, style: style)
        var extraLines: [String] = []
        for snap in payload.snapshots where snap.hasPartialTunnelWarning {
            let verifiedStr = snap.explicitProxyProcesses.isEmpty ? "无" : snap.explicitProxyProcesses.joined(separator: ", ")
            let tunStr = snap.tunProcesses.isEmpty ? "未知进程" : snap.tunProcesses.joined(separator: ", ")
            extraLines.append("  " + style.amber("ℹ \(snap.config.name) 部分走 TUN:") + " 已验证显式代理 [\(verifiedStr)] · 仍走 TUN [\(tunStr)]（原生辅助组件若仍走 TUN，属正常系统栈行为，未直连）")
        }
        let hint = "  " + style.dim("提示: 运行 \(style.brand("ai-netguard")) 打开交互看板 · \(style.brand("ai-netguard audit")) 安全评分 · \(style.brand("ai-netguard status --json")) JSON 输出")
        return ([summaryCard, "", table] + extraLines + [hint]).joined(separator: "\n")
    }

    static func formatRiskPolicy(_ cfg: MonitoredAppConfig, style: TerminalStyle) -> String {
        var tags: [String] = []
        if cfg.freezeOnExitIPChange {
            tags.append(style.amber("◆ 锁IP"))
        }
        if cfg.hasGeoFenceRule {
            let countryPart = cfg.expectedCountries.isEmpty ? "" : cfg.expectedCountries
            let prefixPart = cfg.expectedIPPrefix.isEmpty ? "" : cfg.expectedIPPrefix
            let combined = [countryPart, prefixPart].filter { !$0.isEmpty }.joined(separator: "/")
            tags.append(style.brand(combined))
        }
        if tags.isEmpty {
            return style.dim("浮动")
        }
        return tags.joined(separator: " ")
    }

    private static func overallStatus(for payload: CLIAuditPayload) -> OverallStatus {
        if payload.snapshots.contains(where: { $0.hasDirectLeak || $0.exitIPDriftMessage != nil }) {
            return .leak
        }
        if !payload.health.proxyPortOpen || payload.snapshots.contains(where: { $0.geoViolationMessage != nil || $0.hasTunnelOnlyWarning || $0.hasPartialTunnelWarning }) {
            return .warning
        }
        return .safe
    }

    static func statusJSON(payload: CLIAuditPayload) -> String {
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
                "action": payload.settings.killSwitchAction.rawValue,
                "onExitIPDrift": payload.settings.killSwitchOnExitIPDrift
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
                    "hasTunnelOnlyWarning": snap.hasTunnelOnlyWarning,
                    "hasPartialTunnelWarning": snap.hasPartialTunnelWarning,
                    "requireExplicitProxy": snap.config.requireExplicitProxy,
                    "explicitProxyCount": snap.explicitProxyConnections.count,
                    "tunConnectionsCount": snap.tunConnections.count,
                    "explicitProxyProcesses": snap.explicitProxyProcesses,
                    "tunProcesses": snap.tunProcesses,
                    "directLeakProcesses": snap.directLeakProcesses,
                    "freezeOnExitIPChange": snap.config.freezeOnExitIPChange,
                    "exitIPDrift": snap.exitIPDriftMessage ?? "",
                    "geoViolation": snap.geoViolationMessage ?? "",
                    "customProxyHost": snap.config.customProxyHost,
                    "customProxyPort": snap.config.customProxyPort,
                    "customPolicyName": snap.config.customPolicyName,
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

    static func auditJSON(payload: CLIAuditPayload) -> String {
        let report = payload.report
        let grade = TerminalUI.gradeFor(score: report.score)
        let obj: [String: Any] = [
            "score": report.score,
            "grade": grade.letter,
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
        return prettyJSON(obj)
    }

    // MARK: - Graded Audit Output & Interactive Fix

    static func auditOutput(
        asJSON: Bool,
        probeExit: Bool,
        style: TerminalStyle = .auto()
    ) -> (String, Bool) {
        let payload = collectAuditPayload(probeExit: probeExit)
        let report = payload.report
        let grade = TerminalUI.gradeFor(score: report.score)
        if asJSON {
            return (auditJSON(payload: payload), report.items.filter { !$0.isAdvisory }.allSatisfy(\.passed))
        }

        let bar = TerminalUI.renderProgressBar(score: report.score, maxScore: 100, width: 22, style: style)
        let autoItems = report.items.filter { (!$0.passed || $0.points < $0.maxPoints) && isAutoFixable($0) }
        let manualItems = report.items.filter { (!$0.passed || $0.points < $0.maxPoints) && !isAutoFixable($0) }
        let passedItems = report.items.filter { $0.passed && $0.points == $0.maxPoints }

        let gradeText = report.score >= 90
            ? style.boldGreen("Grade \(grade.letter) · \(grade.label)")
            : (report.score >= 70 ? style.boldBrand("Grade \(grade.letter) · \(grade.label)") : style.boldRed("Grade \(grade.letter) · \(grade.label)"))

        let exitSummary: String
        if let p = payload.claudeProbe, let ip = p.ip, !ip.isEmpty {
            let matchStr = p.matchesExpected == true ? style.green(" ✓") : (p.matchesExpected == false ? style.red(" ✖") : "")
            exitSummary = "\(ip) (\(p.country ?? "?")/\(p.colo ?? "-"))\(matchStr)"
        } else {
            exitSummary = payload.health.proxyPortOpen ? style.dim("未探测") : style.red("代理离线")
        }

        let summaryCard = TerminalUI.renderCard(
            title: "AI NetGuard 安全体检报告",
            rightBadge: gradeText,
            lines: [
                "\(style.dim("安全评分"))  \(bar)  \(style.bold("\(report.score) / 100"))",
                "\(style.dim("检测通道"))  \(payload.health.detectedProxySource) (\(payload.health.detectedProxyHost):\(payload.health.detectedProxyPort))",
                "\(style.dim("当前出口"))  \(exitSummary)    \(style.dim("汇总"))  \(style.green("\(passedItems.count) 通过")) · \(autoItems.isEmpty ? style.dim("0 自动修") : style.amber("\(autoItems.count) 可修")) · \(manualItems.isEmpty ? style.dim("0 手动") : style.red("\(manualItems.count) 手动"))"
            ],
            width: style.cardWidth,
            tone: report.score >= 90 ? .green : (report.score >= 70 ? .brand : .amber),
            style: style
        )

        var sections: [String] = [summaryCard]
        var index = 0

        if !autoItems.isEmpty {
            sections.append("")
            sections.append("  " + style.boldOrange("▸ 可自动修复 (\(autoItems.count))"))
            for item in autoItems {
                index += 1
                sections.append(contentsOf: formatAuditFinding(index: index, item: item, style: style))
            }
        }

        if !manualItems.isEmpty {
            sections.append("")
            sections.append("  " + style.boldAmber("▸ 需手动处理 (\(manualItems.count))"))
            for item in manualItems {
                index += 1
                sections.append(contentsOf: formatAuditFinding(index: index, item: item, style: style))
            }
        }

        if !passedItems.isEmpty {
            sections.append("")
            sections.append("  " + style.boldGreen("▸ 已通过 (\(passedItems.count))"))
            let joined = passedItems.map { item in
                let badge = item.isAdvisory ? "(环境建议)" : "(\(item.points)/\(item.maxPoints))"
                return style.green("✓") + " \(item.title) " + style.dim(badge)
            }
            var currentLine = "    "
            for entry in joined {
                if TerminalUI.displayWidth(currentLine) + TerminalUI.displayWidth(entry) + 3 > style.cardWidth {
                    sections.append(currentLine)
                    currentLine = "    " + entry
                } else {
                    currentLine += (currentLine == "    " ? "" : "   ") + entry
                }
            }
            if currentLine != "    " {
                sections.append(currentLine)
            }
        }

        sections.append("")
        if !autoItems.isEmpty {
            sections.append("  " + style.dim("一键修复: 运行 \(style.brand("ai-netguard audit --fix"))（改前自动备份，支持 \(style.brand("ai-netguard fix undo")) 撤销）"))
        } else {
            sections.append("  " + style.dim("提示: 运行 \(style.brand("ai-netguard")) 打开交互看板，或 \(style.brand("ai-netguard fix undo --list")) 查看配置变更历史"))
        }

        return (sections.joined(separator: "\n"), report.items.filter { !$0.isAdvisory }.allSatisfy(\.passed))
    }

    private static func formatAuditFinding(index: Int, item: HealthCheckItem, style: TerminalStyle) -> [String] {
        let mark = !item.passed ? (item.isAdvisory ? style.amber("▲") : style.red("✖")) : style.amber("▲")
        var lines: [String] = []
        let ptsLabel = item.isAdvisory ? "[环境建议]" : "[\(item.points)/\(item.maxPoints) pts]"
        lines.append("    \(style.bold("\(index).")) \(mark) \(style.bold(item.title))  \(style.dim(ptsLabel))")
        lines.append("       \(item.detail)")
        if let g = item.guidance, !g.isEmpty {
            for wrapped in TerminalUI.wrapLines(g, maxWidth: max(48, style.cardWidth - 10)) {
                lines.append("       " + style.dim(wrapped))
            }
        }
        if let cmd = suggestedFixCommand(for: item) {
            lines.append("       " + style.brand("→ 执行: \(cmd)"))
        }
        return lines
    }

    private static func isAutoFixable(_ item: HealthCheckItem) -> Bool {
        switch item.id {
        case "cli_bound", "exit_baseline", "proxy_port":
            return true
        case "no_leaks":
            return item.fixAction == .enableKillSwitch
        default:
            return false
        }
    }

    private static func suggestedFixCommand(for item: HealthCheckItem) -> String? {
        switch item.id {
        case "proxy_port": return "ai-netguard fix proxy --auto"
        case "no_leaks":
            return item.fixAction == .enableKillSwitch
                ? "ai-netguard fix kill-switch --on --action freeze"
                : "ai-netguard status"
        case "exit_baseline": return "ai-netguard fix lock-exit"
        case "cli_bound": return "ai-netguard fix claude-cli"
        case "macos_firewall": return "open \"x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall\""
        default: return nil
        }
    }

    private struct AuditFixPlanItem {
        let title: String
        let args: [String]
        let affectedPath: String
    }

    static func runInteractiveAuditFix(args: [String], style: TerminalStyle = .auto()) -> CLIExecutionResult {
        let noProbe = args.contains("--no-probe")
        let dryRun = args.contains("--dry-run")
        let autoYes = args.contains("--yes") || args.contains("-y")

        let payload = collectAuditPayload(probeExit: !noProbe)
        var plans: [AuditFixPlanItem] = []

        if !payload.settings.killSwitchEnabled {
            plans.append(AuditFixPlanItem(
                title: "开启断网防泄漏保护 (SIGSTOP 冻结 + 出口 IP 漂移联动)",
                args: ["kill-switch", "--on", "--action", "freeze", "--ip-drift-on"],
                affectedPath: ConfigBackup.shortenHome(ConfigStore.configURL.path)
            ))
        }
        if !payload.health.claudeSettingsBound {
            plans.append(AuditFixPlanItem(
                title: "死绑 Claude Code CLI 代理至 \(payload.health.detectedProxyHost):\(payload.health.detectedProxyPort)",
                args: ["claude-cli"],
                affectedPath: "~/.claude/settings.json"
            ))
        }
        if !payload.health.proxyPortOpen && !payload.settings.autoDetectProxy {
            plans.append(AuditFixPlanItem(
                title: "开启本地代理自动识别",
                args: ["proxy", "--auto"],
                affectedPath: ConfigBackup.shortenHome(ConfigStore.configURL.path)
            ))
        }
        if payload.settings.expectedExitIP.isEmpty, let probe = payload.claudeProbe, let ip = probe.ip, !ip.isEmpty {
            plans.append(AuditFixPlanItem(
                title: "锁定当前出口 IP 为基准: \(ip) (\(probe.country ?? "?"))",
                args: ["lock-exit"],
                affectedPath: ConfigBackup.shortenHome(ConfigStore.configURL.path)
            ))
        }

        if plans.isEmpty {
            let msg = TerminalUI.renderCard(
                title: "无需自动修复",
                rightBadge: style.green("已就绪 ✓"),
                lines: [
                    "当前可自动修复的防漏项均已开启（当前评分: \(payload.report.score)/100）。",
                    "如存在隧道或防火墙提示，请按 `ai-netguard audit` 指引手动开启。"
                ],
                width: style.cardWidth,
                tone: .green,
                style: style
            )
            return CLIExecutionResult(exitCode: 0, output: msg)
        }

        var previewLines: [String] = [
            "修改前将自动备份至 \(ConfigBackup.shortenHome(ConfigBackup.defaultBaseDir.path))",
            ""
        ]
        for (i, p) in plans.enumerated() {
            previewLines.append("  \(style.bold("[\(i + 1)]")) \(p.title)")
            previewLines.append("      " + style.dim("将修改: \(p.affectedPath)  (命令: ai-netguard fix \(p.args.joined(separator: " ")))"))
        }

        print(TerminalUI.renderCard(
            title: dryRun ? "安全修复预览 (Dry-Run 未写入)" : "待应用的安全修复项",
            rightBadge: style.amber("\(plans.count) 项"),
            lines: previewLines,
            width: style.cardWidth,
            tone: .brand,
            style: style
        ))

        if dryRun {
            return CLIExecutionResult(exitCode: 0, output: "  " + style.dim("Dry-run 结束，未修改任何文件。去掉 --dry-run 后执行即可应用。"))
        }

        let selected: [AuditFixPlanItem]
        if autoYes {
            selected = plans
        } else if isatty(STDIN_FILENO) != 0 {
            let prompt = "\n  请选择操作 [\(style.brand("a"))=全部应用 / \(style.brand("1-\(plans.count)"))=逗号分隔序号 / \(style.brand("n"))=取消]: "
            if let data = prompt.data(using: .utf8) {
                FileHandle.standardOutput.write(data)
            }
            guard let answer = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
                return CLIExecutionResult(exitCode: 0, output: "  已取消操作。")
            }
            if answer == "a" || answer == "all" || answer == "y" || answer == "yes" {
                selected = plans
            } else if answer.isEmpty || answer == "n" || answer == "no" || answer == "q" {
                return CLIExecutionResult(exitCode: 0, output: "  已取消，未修改任何配置。")
            } else {
                var picked: [AuditFixPlanItem] = []
                var seenIdx = Set<Int>()
                for tok in answer.split(whereSeparator: { $0 == "," || $0 == " " }) {
                    if let n = Int(tok), n >= 1, n <= plans.count, seenIdx.insert(n).inserted {
                        picked.append(plans[n - 1])
                    }
                }
                selected = picked
            }
        } else {
            return CLIExecutionResult(exitCode: 1, output: "  非交互终端下请附加 --yes 自动确认，或附加 --dry-run 仅预览。")
        }

        guard !selected.isEmpty else {
            return CLIExecutionResult(exitCode: 0, output: "  未选中任何修复项。")
        }

        var resultLines: [String] = []
        var hadError = false
        for item in selected {
            let res = runFixCommand(args: item.args, style: style)
            resultLines.append("  \(res.exitCode == 0 ? style.green("✓") : style.red("✖")) \(res.output)")
            if res.exitCode != 0 {
                hadError = true
            }
        }
        let refreshed = collectAuditPayload(probeExit: !noProbe)
        resultLines.append("")
        resultLines.append("  " + style.bold("修复后安全评分: \(refreshed.report.score)/100") + style.dim("（如需回滚请执行 `ai-netguard fix undo`）"))
        return CLIExecutionResult(exitCode: hadError ? 1 : 0, output: resultLines.joined(separator: "\n"))
    }

    // MARK: - Fix & Rollback Commands

    static func runFixCommand(args: [String], style: TerminalStyle = .plain()) -> CLIExecutionResult {
        guard let target = args.first else {
            return CLIExecutionResult(
                exitCode: 1,
                output: "缺少修复子命令。可选: kill-switch | ip-lock | app-proxy | claude-cli | lock-exit | proxy | geo | all | undo"
            )
        }
        let rest = Array(args.dropFirst())

        if target == "undo" {
            if rest.contains("--list") {
                let records = ConfigBackup.list()
                if records.isEmpty {
                    return CLIExecutionResult(exitCode: 0, output: "暂无配置备份记录。")
                }
                let df = DateFormatter()
                df.dateFormat = "yyyy-MM-dd HH:mm:ss"
                let rows = records.prefix(10).map { rec in
                    [
                        df.string(from: rec.createdAt),
                        rec.reason,
                        rec.files.map { ConfigBackup.shortenHome($0.originalPath) }.joined(separator: ", ")
                    ]
                }
                return CLIExecutionResult(
                    exitCode: 0,
                    output: TerminalUI.renderTable(
                        columns: [.init("时间"), .init("变更说明"), .init("涉及文件")],
                        rows: rows,
                        style: style
                    )
                )
            }
            switch ConfigBackup.undoLast() {
            case .success(let msg): return CLIExecutionResult(exitCode: 0, output: msg)
            case .failure(let err): return CLIExecutionResult(exitCode: 1, output: err.localizedDescription)
            }
        }

        var settings = ConfigStore.load()
        let health = SystemCollectors.collectTunnelHealth(settings: settings)

        switch target {
        case "kill-switch":
            _ = ConfigBackup.snapshot(reason: "fix kill-switch", paths: [ConfigStore.configURL])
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
            _ = ConfigBackup.snapshot(reason: unbind ? "unbind claude-cli" : "bind claude-cli", paths: [ConfigBackup.claudeSettingsURL()])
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
            _ = ConfigBackup.snapshot(reason: "lock-exit", paths: [ConfigStore.configURL])
            settings.expectedExitIP = ip
            settings.expectedExitCountry = probe.country ?? ""
            ConfigStore.save(settings)
            return CLIExecutionResult(exitCode: 0, output: "已锁定基准出口: \(ip) (\(probe.country ?? "?"))")

        case "proxy":
            if rest.contains("--auto") {
                _ = ConfigBackup.snapshot(reason: "fix proxy --auto", paths: [ConfigStore.configURL])
                settings.autoDetectProxy = true
                ConfigStore.save(settings)
                return CLIExecutionResult(exitCode: 0, output: "已启用自动识别系统/本地代理端口")
            }
            guard let host = value(after: "--host", in: rest),
                  let portStr = value(after: "--port", in: rest),
                  let port = Int(portStr) else {
                return CLIExecutionResult(exitCode: 1, output: "用法: ai-netguard fix proxy --auto 或 --host 127.0.0.1 --port 7890")
            }
            _ = ConfigBackup.snapshot(reason: "fix proxy \(host):\(port)", paths: [ConfigStore.configURL])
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
            _ = ConfigBackup.snapshot(reason: "fix geo \(appId)", paths: [ConfigStore.configURL])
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
            _ = ConfigBackup.snapshot(reason: "fix ip-lock \(appId)", paths: [ConfigStore.configURL])
            let enabled = !rest.contains("--off")
            settings.monitoredApps[idx].freezeOnExitIPChange = enabled
            if enabled {
                settings.monitoredApps[idx].protectWithKillSwitch = true
                settings.killSwitchOnExitIPDrift = true
            }
            ConfigStore.save(settings)
            let app = settings.monitoredApps[idx]
            return CLIExecutionResult(exitCode: 0, output: "已\(enabled ? "开启" : "关闭") \(app.name) 出口 IP 变动断网锁")

        case "app-proxy":
            guard let appId = value(after: "--app", in: rest),
                  let idx = settings.monitoredApps.firstIndex(where: { $0.id.lowercased() == appId.lowercased() || $0.name.lowercased() == appId.lowercased() }) else {
                let ids = settings.monitoredApps.map(\.id).joined(separator: ", ")
                return CLIExecutionResult(exitCode: 1, output: "未找到应用。可选 --app: \(ids)")
            }
            _ = ConfigBackup.snapshot(reason: "fix app-proxy \(appId)", paths: [ConfigStore.configURL])
            if rest.contains("--clear") {
                settings.monitoredApps[idx].customProxyHost = ""
                settings.monitoredApps[idx].customProxyPort = 0
                if let pol = value(after: "--policy", in: rest) {
                    settings.monitoredApps[idx].customPolicyName = pol
                }
                ConfigStore.save(settings)
                return CLIExecutionResult(exitCode: 0, output: "已恢复 \(settings.monitoredApps[idx].name) 跟随全局代理")
            }
            let host = value(after: "--host", in: rest) ?? "127.0.0.1"
            guard let portStr = value(after: "--port", in: rest), let port = Int(portStr), port > 0 else {
                return CLIExecutionResult(exitCode: 1, output: "用法: ai-netguard fix app-proxy --app <id> --host 127.0.0.1 --port 7891 或 --clear")
            }
            settings.monitoredApps[idx].customProxyHost = host
            settings.monitoredApps[idx].customProxyPort = port
            if let pol = value(after: "--policy", in: rest) {
                settings.monitoredApps[idx].customPolicyName = pol
            }
            ConfigStore.save(settings)
            return CLIExecutionResult(exitCode: 0, output: "已为 \(settings.monitoredApps[idx].name) 设置独立代理 \(host):\(port)")

        case "all":
            _ = ConfigBackup.snapshot(
                reason: "fix all",
                paths: [ConfigStore.configURL, ConfigBackup.claudeSettingsURL()]
            )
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

    // MARK: - One-Click Claude Anti-Ban Onboarding

    struct ClaudeSetupOutcome {
        let exitCode: Int32
        let text: String
        let markdown: String
        let structured: [String: Any]
    }

    static func runSetupCommand(args: [String], style: TerminalStyle = .plain()) -> CLIExecutionResult {
        guard let target = args.first?.lowercased(), target == "claude" else {
            return CLIExecutionResult(
                exitCode: 1,
                output: "用法: ai-netguard setup claude [--policy <节点名>] [--countries JP] [--action freeze|terminate|alert] [--dry-run] [--yes] [--force] [--json] [--no-probe]"
            )
        }
        let rest = Array(args.dropFirst())
        let asJSON = rest.contains("--json")
        let dryRun = rest.contains("--dry-run")
        let force = rest.contains("--force")
        let noProbe = rest.contains("--no-probe")
        let policy = value(after: "--policy", in: rest)
        let countries = value(after: "--countries", in: rest)
        let actionStr = value(after: "--action", in: rest)

        let outcome = executeClaudeSetup(
            policy: policy,
            countries: countries,
            killSwitchAction: actionStr,
            dryRun: dryRun,
            force: force,
            probeExit: !noProbe,
            style: style
        )
        return CLIExecutionResult(
            exitCode: outcome.exitCode,
            output: asJSON ? prettyJSON(outcome.structured) : outcome.text
        )
    }

    static func executeClaudeSetup(
        policy: String?,
        countries: String?,
        killSwitchAction: String?,
        dryRun: Bool,
        force: Bool,
        probeExit: Bool,
        style: TerminalStyle = .plain()
    ) -> ClaudeSetupOutcome {
        var settings = ConfigStore.load()
        let health = SystemCollectors.collectTunnelHealth(settings: settings)
        var exitProbe: ExitProbeResult? = nil
        var quality: ExitIPQuality? = nil

        let isPureTun = !health.proxyPortOpen && health.shadowrocketTunnelUp
        if probeExit && (health.proxyPortOpen || health.shadowrocketTunnelUp) {
            let pHost = isPureTun ? "" : health.detectedProxyHost
            let pPort = isPureTun ? 0 : health.detectedProxyPort
            exitProbe = SystemCollectors.probeExitIP(
                targetName: "Claude",
                url: "https://claude.ai/cdn-cgi/trace",
                proxyHost: pHost,
                proxyPort: pPort,
                expectedIP: settings.expectedExitIP,
                expectedCountry: settings.expectedExitCountry
            )
            quality = SystemCollectors.probeExitIPQuality(
                proxyHost: pHost,
                proxyPort: pPort
            )
        }

        let resolvedAction: KillSwitchAction = {
            switch killSwitchAction?.lowercased() {
            case "terminate", "sigterm", "kill": return .terminateSIGTERM
            case "alert", "alertonly": return .alertOnly
            case "freeze", "sigstop": return .freezeSIGSTOP
            default: return settings.killSwitchEnabled ? settings.killSwitchAction : .freezeSIGSTOP
            }
        }()

        let probedIP = quality?.ip ?? exitProbe?.ip ?? ""
        let probedCountry = (quality?.country.isEmpty == false ? quality?.country : exitProbe?.country) ?? ""
        let effectiveCountry = (countries?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()).flatMap { $0.isEmpty ? nil : $0 }
            ?? (probedCountry.isEmpty ? "" : probedCountry)

        let unsupported = quality?.isUnsupportedForClaude ?? false
        let datacenter = quality?.isHostingDatacenter ?? false
        let detectedProxyApp = RuleGenerator.detectedAnyProxyApp()
        let suggestedFormat: String = {
            let src = "\(health.detectedProxySource) \(detectedProxyApp?.name ?? "")".lowercased()
            if src.contains("clash") || src.contains("stash") || src.contains("mihomo") { return "clash" }
            if src.contains("surge") { return "surge" }
            if src.contains("quantumult") { return "quantumultx" }
            if src.contains("loon") { return "loon" }
            if src.contains("surfboard") { return "surfboard" }
            if src.contains("sing") || src.contains("hiddify") || src.contains("v2ray") || src.contains("nekobox") { return "singbox" }
            return "shadowrocket"
        }()

        let policyLabel = (policy?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "PROXY"
        let recommendedRuleCmd = "ai-netguard rules --format \(suggestedFormat) --policy \"\(policyLabel)\" --services claude,openai,cursor,gemini"

        var appliedSteps: [String] = []
        var warnings: [String] = []
        if let hint = quality?.riskHint {
            warnings.append(hint)
        } else if !health.proxyPortOpen && !health.shadowrocketTunnelUp {
            warnings.append("本地代理端口 \(health.detectedProxyHost):\(health.detectedProxyPort) 与 TUN 隧道均未在线，无法校验当前出口是否为静态 ISP IP。")
        }

        if unsupported && !force && !dryRun {
            let msg = "当前出口地区 \(probedCountry) 不受 Claude 支持，已中止写入基准 IP。请先在代理客户端切换至美/日/英/新静态 ISP 节点后重试（或附加 --force 强制跳过）。"
            let card = TerminalUI.renderCard(
                title: "Claude 防封引导 — 地区风险拦截",
                rightBadge: style.boldRed("✖ 已拦截"),
                lines: [
                    "\(style.dim("当前出口:")) \(probedIP.isEmpty ? "-" : probedIP) (\(probedCountry))  ·  \(quality?.verdict ?? "不支持地区")",
                    msg,
                    "建议步骤: 在代理客户端切换静态住宅/ISP 节点后，重新运行 `ai-netguard setup claude`。"
                ],
                width: style.cardWidth,
                tone: .red,
                style: style
            )
            let md = "### Claude Anti-Ban Setup — Blocked\n\n- **Exit:** `\(probedIP)` (\(probedCountry))\n- **Reason:** \(msg)"
            let structured: [String: Any] = [
                "dryRun": false,
                "applied": false,
                "blockedReason": msg,
                "exitIP": probedIP,
                "exitCountry": probedCountry,
                "ispQuality": quality.map {
                    [
                        "isp": $0.isp, "org": $0.org, "asn": $0.asn,
                        "isDatacenter": $0.isHostingDatacenter,
                        "isUnsupported": $0.isUnsupportedForClaude,
                        "verdict": $0.verdict
                    ] as [String: Any]
                } as Any,
                "recommendedRuleCommand": recommendedRuleCmd
            ]
            return ClaudeSetupOutcome(exitCode: 2, text: card, markdown: md, structured: structured)
        }

        if !dryRun {
            _ = ConfigBackup.snapshot(
                reason: "setup claude",
                paths: [ConfigStore.configURL, ConfigBackup.claudeSettingsURL()]
            )

            if !health.proxyPortOpen && !settings.autoDetectProxy {
                settings.autoDetectProxy = true
                appliedSteps.append("已开启自动识别本地/系统代理端口")
            }

            settings.killSwitchEnabled = true
            settings.killSwitchAction = resolvedAction
            settings.killSwitchOnExitIPDrift = true
            if settings.exitProbeIntervalSeconds > 10 {
                settings.exitProbeIntervalSeconds = 10
            }
            appliedSteps.append("已开启断网防漏保护（\(resolvedAction.shortLabel)）与出口 IP 漂移联动（每 \(Int(settings.exitProbeIntervalSeconds))s 探测）")

            if let claudeIdx = settings.monitoredApps.firstIndex(where: { $0.id == "claude" }) {
                settings.monitoredApps[claudeIdx].enabled = true
                settings.monitoredApps[claudeIdx].isPriority = true
                settings.monitoredApps[claudeIdx].requireExplicitProxy = true
                settings.monitoredApps[claudeIdx].protectWithKillSwitch = true
                settings.monitoredApps[claudeIdx].freezeOnExitIPChange = true
                if !effectiveCountry.isEmpty {
                    settings.monitoredApps[claudeIdx].expectedCountries = effectiveCountry
                }
                if let policy, !policy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    settings.monitoredApps[claudeIdx].customPolicyName = policy.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if !effectiveCountry.isEmpty {
                appliedSteps.append("已为 Claude 开启：严格代理检测 + 换 IP 自动冻结(锁IP) + 允许国家 [\(effectiveCountry)]")
            } else {
                warnings.append("未能探测到当前出口国家，已跳过地区锁定（代理连通后可再次点击一键配置或手动设置国家）。")
                appliedSteps.append("已为 Claude 开启：严格代理检测 + 换 IP 自动冻结(锁IP)（未写死国家，代理连通后可自动锁区）")
            }

            if !probedIP.isEmpty {
                settings.expectedExitIP = probedIP
                settings.expectedExitCountry = probedCountry.isEmpty ? effectiveCountry : probedCountry
                appliedSteps.append("已锁定基准静态出口: \(settings.expectedExitIP) (\(settings.expectedExitCountry))")
            }

            if isPureTun {
                appliedSteps.append("纯 TUN 模式无需写死本地端口到 ~/.claude/settings.json，已由 TUN 路由监控与断网锁护航")
            } else {
                switch ConfigStore.toggleClaudeCLIProxyLock(
                    enable: true,
                    host: health.detectedProxyHost,
                    port: health.detectedProxyPort
                ) {
                case .success(let msg):
                    appliedSteps.append(msg)
                case .failure(let err):
                    warnings.append("Claude CLI 代理死绑失败: \(err.localizedDescription)")
                }
            }

            ConfigStore.save(settings)
        } else {
            let countryDesc = effectiveCountry.isEmpty ? "待连通后锁定当前国家" : "允许国家 [\(effectiveCountry)]"
            let cliPlan = isPureTun
                ? "检测到纯 TUN 模式：不改写 ~/.claude/settings.json，由 TUN 路由监控与断网锁护航"
                : "将死绑 ~/.claude/settings.json 至 \(health.detectedProxyHost):\(health.detectedProxyPort)"
            appliedSteps = [
                "将开启断网保护（\(resolvedAction.shortLabel)）+ 出口 IP 漂移联动",
                "将为 Claude 开启：严检虚拟隧道/代理 + 换 IP 自动冻结(锁IP)（\(countryDesc)）",
                probedIP.isEmpty ? "若通道在线，将锁定当前静态出口 IP 为基准" : "将锁定基准出口 IP: \(probedIP) (\(probedCountry))",
                cliPlan
            ]
        }

        let afterReport = collectAuditPayload(probeExit: false, cachedProbe: exitProbe).report
        let afterGrade = TerminalUI.gradeFor(score: afterReport.score)

        let ispLine: String
        if let q = quality {
            let ispDesc = [q.isp, q.asn].filter { !$0.isEmpty }.joined(separator: " ")
            let badge = q.isUnsupportedForClaude ? style.red("✖ \(q.verdict)")
                : (q.isHostingDatacenter ? style.amber("▲ \(q.verdict)") : style.green("✓ \(q.verdict)"))
            ispLine = "\(q.ip) (\(q.country)\(q.city.isEmpty ? "" : "/\(q.city)")) · \(ispDesc.isEmpty ? "未知运营商" : ispDesc)  \(badge)"
        } else if !probedIP.isEmpty {
            ispLine = "\(probedIP) (\(probedCountry))  " + style.dim("(未获取 ASN 详情)")
        } else {
            ispLine = style.amber("尚未探测到外网出口（请先启动代理软件并保持端口在线）")
        }

        var cardLines: [String] = [
            "\(style.dim("当前出口:"))  \(ispLine)",
            "\(style.dim("代理通道:"))  \(health.detectedProxySource) (\(health.detectedProxyHost):\(health.detectedProxyPort))",
            ""
        ]
        if !warnings.isEmpty {
            for w in warnings {
                cardLines.append(style.amber("⚠ \(w)"))
            }
            cardLines.append("")
        }
        cardLines.append(style.bold(dryRun ? "计划执行的防封配置:" : "已完成的防封配置:"))
        for step in appliedSteps {
            cardLines.append("  \(style.green("✓")) \(step)")
        }
        cardLines.append("")
        cardLines.append("\(style.dim("当前体检:"))  \(style.bold("\(afterReport.score)/100 (Grade \(afterGrade.letter))"))")
        cardLines.append("\(style.dim("分流规则:"))  \(style.brand(recommendedRuleCmd))")
        if !dryRun {
            cardLines.append("\(style.dim("回滚命令:"))  ai-netguard fix undo")
        }

        let badge = dryRun ? style.amber("Dry-Run 预览") : (datacenter ? style.amber("已启用 · 建议换 ISP 节点") : style.boldGreen("已就绪 ✓"))
        let card = TerminalUI.renderCard(
            title: "Claude 防封网络环境一键配置",
            rightBadge: badge,
            lines: cardLines,
            width: style.cardWidth,
            tone: (datacenter || unsupported) ? .amber : .green,
            style: style
        )

        var mdLines: [String] = [
            "### Claude Anti-Ban Setup (\(dryRun ? "Dry-Run Preview" : "Applied"))",
            "",
            "- **Exit IP:** `\(probedIP.isEmpty ? "unknown" : probedIP)` (`\(probedCountry.isEmpty ? "-" : probedCountry)`)",
            "- **ISP / Quality:** \(quality.map { "\($0.verdict) (\([$0.isp, $0.asn].filter { !$0.isEmpty }.joined(separator: " ")))" } ?? "not probed")",
            "- **Audit Score:** **\(afterReport.score)/100 (Grade \(afterGrade.letter))**",
            ""
        ]
        if !warnings.isEmpty {
            mdLines.append("**Warnings:**")
            for w in warnings { mdLines.append("- \(w)") }
            mdLines.append("")
        }
        mdLines.append("**\(dryRun ? "Planned actions" : "Applied actions"):**")
        for s in appliedSteps { mdLines.append("- \(s)") }
        mdLines.append("")
        mdLines.append("**Next step (generate client split rules):** `\(recommendedRuleCmd)`")

        let structured: [String: Any] = [
            "dryRun": dryRun,
            "applied": !dryRun,
            "auditScore": afterReport.score,
            "auditGrade": afterGrade.letter,
            "proxy": [
                "source": health.detectedProxySource,
                "host": health.detectedProxyHost,
                "port": health.detectedProxyPort,
                "portOpen": health.proxyPortOpen
            ],
            "exitIP": probedIP,
            "exitCountry": probedCountry,
            "ispQuality": quality.map {
                [
                    "isp": $0.isp, "org": $0.org, "asn": $0.asn,
                    "city": $0.city,
                    "isDatacenter": $0.isHostingDatacenter,
                    "isUnsupported": $0.isUnsupportedForClaude,
                    "verdict": $0.verdict,
                    "riskHint": $0.riskHint ?? ""
                ] as [String: Any]
            } as Any,
            "appliedSteps": appliedSteps,
            "warnings": warnings,
            "recommendedRuleCommand": recommendedRuleCmd,
            "questionsForUser": [
                "Confirm whether your proxy client has a dedicated static residential/ISP node for Claude (and its exact node/policy name).",
                "Ask whether other apps like Antigravity or Cursor need a different exit region/node (for example US) via split rules."
            ]
        ]

        return ClaudeSetupOutcome(
            exitCode: 0,
            text: card,
            markdown: mdLines.joined(separator: "\n"),
            structured: structured
        )
    }

    // MARK: - MCP Subcommand (stdio loop / install / config)

    private static func runMCPSubcommand(args: [String], style: TerminalStyle) -> Int32 {
        guard let sub = args.first else {
            MCPServer.runStdioLoop()
            return 0
        }
        switch sub {
        case "config":
            let client = value(after: "--client", in: Array(args.dropFirst())) ?? "generic"
            if client == "claude" {
                print(AgentPromptBuilder.claudeMCPAddCommand())
            } else {
                print(AgentPromptBuilder.mcpJSONSnippet())
            }
            return 0
        case "install":
            let res = runMCPInstallCommand(args: Array(args.dropFirst()), style: style)
            print(res.output)
            return res.exitCode
        default:
            fputs("未知 mcp 子命令: \(sub)（支持 ai-netguard mcp | ai-netguard mcp install --client claude|cursor|antigravity | ai-netguard mcp config）\n", stderr)
            return 1
        }
    }

    static func runMCPInstallCommand(args: [String], style: TerminalStyle = .plain()) -> CLIExecutionResult {
        let clientRaw = (value(after: "--client", in: args) ?? "claude").lowercased()
        let dryRun = args.contains("--dry-run")
        let home = FileManager.default.homeDirectoryForCurrentUser

        let targetURL: URL
        let clientName: String
        switch clientRaw {
        case "claude", "claude-code":
            clientName = "Claude Code"
            targetURL = home.appendingPathComponent(".claude.json")
        case "cursor":
            clientName = "Cursor"
            targetURL = home.appendingPathComponent(".cursor/mcp.json")
        case "antigravity", "agy":
            clientName = "Antigravity"
            targetURL = home.appendingPathComponent(".gemini/antigravity/mcp_config.json")
        default:
            return CLIExecutionResult(exitCode: 1, output: "不支持的 --client: \(clientRaw)（可选: claude | cursor | antigravity）")
        }

        let exePath = AgentPromptBuilder.resolvedExecutablePath
        let entry: [String: Any] = [
            "command": exePath,
            "args": ["mcp"]
        ]

        var root: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: targetURL.path),
           let raw = try? Data(contentsOf: targetURL),
           let existing = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
            root = existing
        }
        var servers = (root["mcpServers"] as? [String: Any]) ?? [:]
        servers["ai-netguard"] = entry
        root["mcpServers"] = servers

        guard let outData = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) else {
            return CLIExecutionResult(exitCode: 1, output: "序列化 MCP 配置 JSON 失败")
        }

        if dryRun {
            let previewObj: [String: Any] = ["mcpServers": ["ai-netguard": entry]]
            let preview = prettyJSON(previewObj)
            return CLIExecutionResult(
                exitCode: 0,
                output: "Dry-Run（未写入）→ 目标文件: \(ConfigBackup.shortenHome(targetURL.path))\n即将写入/合并 `mcpServers.ai-netguard` 节点（其余 \(max(0, servers.count - 1)) 个已有 MCP 配置将原样保留）：\n\(preview)"
            )
        }

        _ = ConfigBackup.snapshot(reason: "mcp install \(clientRaw)", paths: [targetURL])
        do {
            try FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try outData.write(to: targetURL, options: .atomic)
            let msg = TerminalUI.renderCard(
                title: "已安装 AI NetGuard MCP Server",
                rightBadge: style.green("✓ \(clientName)"),
                lines: [
                    "\(style.dim("配置文件:")) \(ConfigBackup.shortenHome(targetURL.path))",
                    "\(style.dim("启动命令:")) \(exePath) mcp",
                    "\(style.dim("撤销变更:")) ai-netguard fix undo"
                ],
                width: style.cardWidth,
                tone: .green,
                style: style
            )
            return CLIExecutionResult(exitCode: 0, output: msg)
        } catch {
            return CLIExecutionResult(exitCode: 1, output: "写入失败: \(error.localizedDescription)")
        }
    }

    // MARK: - App Management & One-Step Per-App Routing

    struct AppRouteRequest {
        let appQuery: String
        var bundlePath: String? = nil
        var processPatterns: [String]? = nil
        var policy: String? = nil
        var countries: String? = nil
        var ipPrefix: String? = nil
        var domains: [String]? = nil
        var proxyHost: String? = nil
        var proxyPort: Int? = nil
        var ipLock: Bool? = nil
        var killSwitch: Bool? = nil
        var requireExplicitProxy: Bool? = nil
        var probeURL: String? = nil
    }

    struct AppMutationOutcome {
        let exitCode: Int32
        let message: String
        let structured: [String: Any]
    }

    static func appDictionary(_ app: MonitoredAppConfig) -> [String: Any] {
        [
            "id": app.id,
            "name": app.name,
            "bundlePath": app.bundlePath ?? "",
            "processPatterns": app.processPatterns,
            "enabled": app.enabled,
            "protectWithKillSwitch": app.protectWithKillSwitch,
            "freezeOnExitIPChange": app.freezeOnExitIPChange,
            "requireExplicitProxy": app.requireExplicitProxy,
            "expectedCountries": app.expectedCountries,
            "expectedIPPrefix": app.expectedIPPrefix,
            "customPolicyName": app.customPolicyName,
            "customRuleDomains": app.customRuleDomains,
            "customProxyHost": app.customProxyHost,
            "customProxyPort": app.customProxyPort,
            "probeURL": app.probeURL
        ]
    }

    private static func findMatchingInstalledApp(query: String, installed: [InstalledAppInfo]) -> InstalledAppInfo? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return nil }
        if let exact = installed.first(where: { $0.name.lowercased() == q || $0.bundlePath.lowercased() == q }) {
            return exact
        }
        if let prefix = installed.first(where: { $0.name.lowercased().hasPrefix(q) }) {
            return prefix
        }
        return installed.first(where: { $0.name.lowercased().contains(q) })
    }

    private static func findMonitoredAppIndex(query: String, in apps: [MonitoredAppConfig]) -> Int? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return nil }
        if let exact = apps.firstIndex(where: {
            $0.id.lowercased() == q
                || $0.name.lowercased() == q
                || ($0.bundlePath?.lowercased() == q)
        }) {
            return exact
        }
        return apps.firstIndex(where: {
            $0.name.lowercased().contains(q) || $0.id.lowercased().contains(q)
        })
    }

    static func upsertMonitoredApp(
        _ req: AppRouteRequest,
        installedApps: [InstalledAppInfo] = ConfigStore.scanInstalledApplications(),
        saveChanges: Bool = true
    ) -> AppMutationOutcome {
        let trimmedQuery = req.appQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            return AppMutationOutcome(exitCode: 1, message: "必须提供应用名或 ID（--app）", structured: ["success": false, "error": "missing app"])
        }

        var settings = ConfigStore.load()
        if saveChanges {
            _ = ConfigBackup.snapshot(reason: "app route \(trimmedQuery)", paths: [ConfigStore.configURL])
        }

        let created: Bool
        let targetIdx: Int
        if let existingIdx = findMonitoredAppIndex(query: trimmedQuery, in: settings.monitoredApps) {
            created = false
            targetIdx = existingIdx
            settings.monitoredApps[targetIdx].enabled = true
        } else {
            created = true
            let matchedBundle = req.bundlePath.flatMap { $0.isEmpty ? nil : $0 }
                ?? findMatchingInstalledApp(query: trimmedQuery, installed: installedApps)?.bundlePath
            let matchedInfo = matchedBundle.map { path in
                InstalledAppInfo(
                    name: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
                    bundlePath: path
                )
            }
            let displayName = matchedInfo?.name ?? trimmedQuery
            let existingIds = Set(settings.monitoredApps.map(\.id))
            let newId = MonitoredAppConfig.inferAppId(from: displayName, existingIds: existingIds)
            let patterns: [String] = {
                if let p = req.processPatterns, !p.isEmpty { return p }
                if let bp = matchedBundle { return [bp] }
                return [trimmedQuery]
            }()
            let suggestedDomains = MonitoredAppConfig.suggestedRuleDomains(forAppName: displayName, id: newId)
            let newApp = MonitoredAppConfig(
                id: newId,
                name: displayName,
                bundlePath: matchedBundle,
                processPatterns: patterns,
                enabled: true,
                isPriority: false,
                requireExplicitProxy: false,
                protectWithKillSwitch: true,
                freezeOnExitIPChange: false,
                iconSymbol: matchedBundle != nil ? "app.badge.checkmark" : "terminal",
                probeURL: MonitoredAppConfig.defaultProbeURL(for: newId, appName: displayName),
                customRuleDomains: suggestedDomains
            )
            settings.monitoredApps.append(newApp)
            targetIdx = settings.monitoredApps.count - 1
        }

        if let bp = req.bundlePath, !bp.isEmpty {
            settings.monitoredApps[targetIdx].bundlePath = bp
            if !settings.monitoredApps[targetIdx].processPatterns.contains(bp) {
                settings.monitoredApps[targetIdx].processPatterns.insert(bp, at: 0)
            }
        }
        if let pats = req.processPatterns, !pats.isEmpty {
            settings.monitoredApps[targetIdx].processPatterns = pats
        }
        if let pol = req.policy {
            settings.monitoredApps[targetIdx].customPolicyName = pol.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let c = req.countries {
            settings.monitoredApps[targetIdx].expectedCountries = c.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        }
        if let p = req.ipPrefix {
            settings.monitoredApps[targetIdx].expectedIPPrefix = p.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let doms = req.domains {
            settings.monitoredApps[targetIdx].customRuleDomains = doms
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        } else if settings.monitoredApps[targetIdx].customRuleDomains.isEmpty {
            let suggested = MonitoredAppConfig.suggestedRuleDomains(
                forAppName: settings.monitoredApps[targetIdx].name,
                id: settings.monitoredApps[targetIdx].id
            )
            if !suggested.isEmpty {
                settings.monitoredApps[targetIdx].customRuleDomains = suggested
            }
        }
        if let port = req.proxyPort {
            if port <= 0 {
                settings.monitoredApps[targetIdx].customProxyHost = ""
                settings.monitoredApps[targetIdx].customProxyPort = 0
            } else {
                let h = (req.proxyHost ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                settings.monitoredApps[targetIdx].customProxyHost = h.isEmpty ? "127.0.0.1" : h
                settings.monitoredApps[targetIdx].customProxyPort = port
            }
        } else if let host = req.proxyHost, !host.isEmpty, settings.monitoredApps[targetIdx].customProxyPort > 0 {
            settings.monitoredApps[targetIdx].customProxyHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let lock = req.ipLock {
            settings.monitoredApps[targetIdx].freezeOnExitIPChange = lock
            if lock {
                settings.monitoredApps[targetIdx].protectWithKillSwitch = true
                settings.killSwitchOnExitIPDrift = true
            }
        }
        if let ks = req.killSwitch {
            settings.monitoredApps[targetIdx].protectWithKillSwitch = ks
        }
        if let reqExplicit = req.requireExplicitProxy {
            settings.monitoredApps[targetIdx].requireExplicitProxy = reqExplicit
        }
        if let probe = req.probeURL, !probe.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            settings.monitoredApps[targetIdx].probeURL = probe.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if saveChanges {
            ConfigStore.save(settings)
        }

        let app = settings.monitoredApps[targetIdx]
        var details: [String] = []
        if !app.customPolicyName.isEmpty { details.append("节点=\(app.customPolicyName)") }
        if !app.expectedCountries.isEmpty { details.append("国家=\(app.expectedCountries)") }
        if app.customProxyPort > 0 { details.append("独立端口=\(app.customProxyHost):\(app.customProxyPort)") }
        if !app.customRuleDomains.isEmpty { details.append("域名=\(app.customRuleDomains.count)条") }
        let msg = "\(created ? "已新增并配置" : "已更新") \(app.name) (\(app.id))"
            + (details.isEmpty ? "" : " [" + details.joined(separator: ", ") + "]")
        let structured: [String: Any] = [
            "success": true,
            "created": created,
            "message": msg,
            "app": appDictionary(app)
        ]
        return AppMutationOutcome(exitCode: 0, message: msg, structured: structured)
    }

    static func removeMonitoredApp(appQuery: String, saveChanges: Bool = true) -> AppMutationOutcome {
        let trimmed = appQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var settings = ConfigStore.load()
        guard let idx = findMonitoredAppIndex(query: trimmed, in: settings.monitoredApps) else {
            return AppMutationOutcome(exitCode: 1, message: "未找到应用: \(trimmed)", structured: ["success": false, "error": "not found"])
        }
        let target = settings.monitoredApps[idx]
        if target.id == "claude" {
            return AppMutationOutcome(exitCode: 1, message: "内置核心保护应用 Claude 不可移除", structured: ["success": false, "error": "cannot remove claude"])
        }
        if saveChanges {
            _ = ConfigBackup.snapshot(reason: "app remove \(target.id)", paths: [ConfigStore.configURL])
            settings.monitoredApps.remove(at: idx)
            ConfigStore.save(settings)
        }
        return AppMutationOutcome(
            exitCode: 0,
            message: "已移除监控应用 \(target.name) (\(target.id))",
            structured: ["success": true, "removedId": target.id, "removedName": target.name]
        )
    }

    static func runAppCommand(args: [String], style: TerminalStyle = .plain()) -> CLIExecutionResult {
        let sub = args.first?.lowercased() ?? "list"
        let rest = Array(args.dropFirst())
        let asJSON = args.contains("--json")

        switch sub {
        case "list":
            let settings = ConfigStore.load()
            if asJSON {
                return CLIExecutionResult(exitCode: 0, output: prettyJSON(["apps": settings.monitoredApps.map(appDictionary)]))
            }
            let rows = settings.monitoredApps.map { app in
                [
                    app.id,
                    app.name,
                    app.enabled ? "启用" : "停用",
                    app.expectedCountries.isEmpty ? "-" : app.expectedCountries,
                    app.customPolicyName.isEmpty ? "-" : app.customPolicyName,
                    app.customProxyPort > 0 ? "\(app.customProxyHost):\(app.customProxyPort)" : "全局",
                    app.customRuleDomains.isEmpty ? "-" : "\(app.customRuleDomains.count)域"
                ]
            }
            let table = TerminalUI.renderTable(
                columns: [
                    .init("ID"), .init("名称"), .init("状态"), .init("国家"),
                    .init("规则节点"), .init("端口"), .init("自定义域名")
                ],
                rows: rows,
                style: style
            )
            return CLIExecutionResult(exitCode: 0, output: table)

        case "route", "add":
            if rest.contains("--help") || rest.contains("-h") {
                return CLIExecutionResult(
                    exitCode: 0,
                    output: "用法: ai-netguard app route --app \"Google Chrome\" [--policy US-Node] [--countries US] [--domains google.com,youtube.com] [--port 7891] [--ip-lock|--no-ip-lock] [--verify] [--json]"
                )
            }
            guard let appQuery = value(after: "--app", in: rest) ?? value(after: "--name", in: rest) else {
                return CLIExecutionResult(
                    exitCode: 1,
                    output: "用法: ai-netguard app route --app \"Google Chrome\" [--policy US-Node] [--countries US] [--domains google.com,googleapis.com] [--port 7891] [--ip-lock|--no-ip-lock] [--verify] [--json]"
                )
            }
            let patterns = value(after: "--pattern", in: rest).map {
                $0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            }
            let domains = value(after: "--domains", in: rest).map {
                $0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            }
            let portVal = value(after: "--port", in: rest).flatMap(Int.init)
            let ipLock: Bool? = rest.contains("--ip-lock") ? true : (rest.contains("--no-ip-lock") ? false : nil)
            let killSwitch: Bool? = rest.contains("--kill-switch") ? true : (rest.contains("--no-kill-switch") ? false : nil)

            let outcome = upsertMonitoredApp(AppRouteRequest(
                appQuery: appQuery,
                bundlePath: value(after: "--bundle", in: rest),
                processPatterns: patterns,
                policy: value(after: "--policy", in: rest),
                countries: value(after: "--countries", in: rest),
                ipPrefix: value(after: "--ip-prefix", in: rest),
                domains: domains,
                proxyHost: value(after: "--host", in: rest),
                proxyPort: portVal,
                ipLock: ipLock,
                killSwitch: killSwitch,
                probeURL: value(after: "--probe-url", in: rest)
            ))
            if outcome.exitCode == 0 && rest.contains("--verify") {
                let verifyRes = verifyAppRoute(
                    appQuery: appQuery,
                    explicitURL: value(after: "--probe-url", in: rest),
                    explicitCountries: value(after: "--countries", in: rest)
                )
                var merged = outcome.structured
                merged["verification"] = verifyRes.structured
                merged["verified"] = verifyRes.passed
                let exitCode: Int32 = verifyRes.passed ? 0 : 2
                if asJSON {
                    return CLIExecutionResult(exitCode: exitCode, output: prettyJSON(merged))
                }
                let prefix = style.green("✓ ") + outcome.message
                let verLine = (verifyRes.passed ? style.green("✓ 实测验证通过: ") : style.amber("⚠ 配置已写入但实测未生效: ")) + verifyRes.message
                return CLIExecutionResult(exitCode: exitCode, output: prefix + "\n" + verLine)
            }
            if asJSON {
                return CLIExecutionResult(exitCode: outcome.exitCode, output: prettyJSON(outcome.structured))
            }
            return CLIExecutionResult(exitCode: outcome.exitCode, output: (outcome.exitCode == 0 ? style.green("✓ ") : style.red("✖ ")) + outcome.message)

        case "remove", "rm", "delete":
            guard let appQuery = value(after: "--app", in: rest) else {
                return CLIExecutionResult(exitCode: 1, output: "用法: ai-netguard app remove --app <id-or-name> [--json]")
            }
            let outcome = removeMonitoredApp(appQuery: appQuery)
            if asJSON {
                return CLIExecutionResult(exitCode: outcome.exitCode, output: prettyJSON(outcome.structured))
            }
            return CLIExecutionResult(exitCode: outcome.exitCode, output: (outcome.exitCode == 0 ? style.green("✓ ") : style.red("✖ ")) + outcome.message)

        case "help", "--help", "-h":
            return CLIExecutionResult(
                exitCode: 0,
                output: """
                用法: ai-netguard app <list|route|remove> [参数]
                  list                                  列出当前全部监控应用与分流配置
                  route --app <应用名> [选项]            一步新增或更新应用分流（自动匹配 .app + 预填域名）
                    --policy <节点名>                   代理客户端节点或策略组名
                    --countries <US|JP|!CN>             允许或禁止的出口国家代码
                    --domains <d1,d2>                   自定义规则域名后缀
                    --port <本地端口>                   独立本地代理端口（0=跟随全局）
                    --ip-lock / --no-ip-lock            是否开启同国家换 IP 冻结
                    --verify                            写入后立即实测规则/出口是否真实生效
                    --json                              输出结构化 JSON
                  remove --app <应用名或ID>             移除监控应用
                """
            )

        default:
            return CLIExecutionResult(exitCode: 1, output: "用法: ai-netguard app <list|route|remove> ...")
        }
    }

    // MARK: - Rules & Dry-Run Output

    /// `ai-netguard rules --patch-no-resolve <.conf>`：为 [Rule] 段的 IP 规则补 no-resolve，输出到同目录 *.fixed.conf。
    static func runPatchNoResolveCommand(confPath: String, style: TerminalStyle = .plain()) -> CLIExecutionResult {
        let url = URL(fileURLWithPath: confPath)
        guard !confPath.isEmpty, FileManager.default.fileExists(atPath: confPath),
              let input = try? String(contentsOf: url, encoding: .utf8) else {
            return CLIExecutionResult(exitCode: 1, output: "✖ 无法读取配置文件：\(confPath)")
        }
        if confPath.lowercased().hasSuffix(".db") || confPath.contains("Mobile Documents") {
            return CLIExecutionResult(exitCode: 1, output: "✖ 安全拦截：不要直接处理 iCloud 托管的 .db，请先在 Shadowrocket 导出纯文本 .conf")
        }
        let r = RuleGenerator.patchNoResolve(confText: input)
        let outPath = url.deletingPathExtension().lastPathComponent + ".fixed.conf"
        let outURL = url.deletingLastPathComponent().appendingPathComponent(outPath)
        do {
            try r.patched.write(to: outURL, atomically: true, encoding: .utf8)
        } catch {
            return CLIExecutionResult(exitCode: 1, output: "✖ 写入失败：\(error.localizedDescription)")
        }
        return CLIExecutionResult(
            exitCode: 0,
            output: """
            ✓ 已为 \(r.changedCount) 条规则追加 no-resolve（行数不变，其他段原样保留）
            原文件：\(url.path)
            结果：\(outURL.path)
            注意：若原文件来自订阅，订阅更新会覆盖修改；请把 .fixed.conf 作为本地配置使用，或关闭订阅自动更新。
            """
        )
    }

    static func runRulesCommand(args: [String], style: TerminalStyle = .plain()) -> CLIExecutionResult {
        if args.contains("--help") || args.contains("-h") {
            return CLIExecutionResult(
                exitCode: 0,
                output: """
                用法: ai-netguard rules [选项]
                  --format <格式>           shadowrocket | clash | surge | quantumultx | loon | surfboard | singbox
                  --app <应用名或ID>        仅生成单个应用的独立分流规则/模块（Shadowrocket 默认命名为 AI NetGuard · <应用名>）
                  --module-name <模块名>    自定义模块名（#!name=...，适用于 shadowrocket / surge / loon）
                  --policy <默认节点>       默认节点或策略组名（默认 PROXY；使用 --include-apps 时作为兜底节点）
                  --services <列表>         claude,openai,cursor,grok,gemini 或 none（仅输出自定义应用）
                  --service-policy <映射>   如 claude=JP-ISP,gemini=US-Node（优先级高于配置文件）
                  --include-apps            继承 config.json 中各内置服务及自定义应用的独立节点名与域名
                  --custom-app <规格>       临时追加自定义应用，格式 "Name|Policy|d1,d2|proc1,proc2"
                  --out <文件路径>          导出到指定文件
                  --patch-no-resolve <.conf>  为现有 Shadowrocket .conf 的 [Rule] 段补 no-resolve，
                                            结果写到同目录 *.fixed.conf（不覆盖原文件）
                """
            )
        }

        if let confPath = value(after: "--patch-no-resolve", in: args)?.trimmingCharacters(in: .whitespaces) {
            return runPatchNoResolveCommand(confPath: (confPath as NSString).expandingTildeInPath, style: style)
        }

        let formatStr = (value(after: "--format", in: args) ?? "shadowrocket").lowercased()
        let format: RuleClientFormat
        switch formatStr {
        case "shadowrocket", "sr": format = .shadowrocket
        case "clash", "mihomo", "flclash", "stash": format = .clash
        case "surge": format = .surge
        case "quantumultx", "quanx", "qx": format = .quantumultX
        case "loon": format = .loon
        case "surfboard": format = .surfboard
        case "singbox", "sing-box", "v2ray", "hiddify": format = .singBox
        default:
            return CLIExecutionResult(exitCode: 1, output: "未知格式: \(formatStr)（支持 shadowrocket | clash | surge | quantumultx | loon | surfboard | singbox）")
        }

        let policy = value(after: "--policy", in: args) ?? "PROXY"
        let moduleNameArg = value(after: "--module-name", in: args)
        let generated: String

        if let appArg = value(after: "--app", in: args)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !appArg.isEmpty {
            let settings = ConfigStore.load()
            let lowerApp = appArg.lowercased()
            let explicitPolicy = value(after: "--policy", in: args)?
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let targetApp: MonitoredAppConfig
            if let matched = settings.monitoredApps.first(where: {
                $0.id.lowercased() == lowerApp || $0.name.lowercased() == lowerApp
            }) {
                var copy = matched
                if let explicitPolicy, !explicitPolicy.isEmpty {
                    copy.customPolicyName = explicitPolicy
                }
                targetApp = copy
            } else {
                let inferredId = MonitoredAppConfig.inferAppId(from: appArg, existingIds: [])
                let effectivePol = (explicitPolicy?.isEmpty == false ? explicitPolicy : nil) ?? "PROXY"
                targetApp = MonitoredAppConfig(
                    id: inferredId,
                    name: appArg,
                    bundlePath: nil,
                    processPatterns: [appArg],
                    enabled: true,
                    isPriority: false,
                    requireExplicitProxy: false,
                    iconSymbol: "app",
                    customPolicyName: effectivePol,
                    customRuleDomains: MonitoredAppConfig.suggestedRuleDomains(forAppName: appArg, id: inferredId)
                )
            }
            generated = RuleGenerator.generateSingleApp(
                format: format,
                app: targetApp,
                defaultPolicy: "PROXY",
                moduleNameOverride: moduleNameArg
            ).rules
        } else {
            let hasExplicitServices = value(after: "--services", in: args) != nil
            let servicesRaw = value(after: "--services", in: args) ?? "claude,openai,cursor"
            let explicitNoServices = servicesRaw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "none"
            var services = Set<RuleServiceGroup>()
            if !explicitNoServices {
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
            }

            var perServicePolicies: [RuleServiceGroup: String] = [:]
            var customApps: [RuleGenerator.CustomAppRuleSpec] = []
            if args.contains("--include-apps") {
                let settings = ConfigStore.load()
                let savedServicePolicies = RuleGenerator.perServicePolicies(from: settings)
                for (svc, pol) in savedServicePolicies {
                    perServicePolicies[svc] = pol
                    if !hasExplicitServices && !explicitNoServices {
                        services.insert(svc)
                    }
                }
                customApps.append(contentsOf: RuleGenerator.customApps(from: settings, fallbackPolicy: policy))
            }
            if let rawPairs = value(after: "--service-policy", in: args) {
                for pair in rawPairs.split(separator: ",") {
                    let kv = pair.split(separator: "=", maxSplits: 1)
                    guard kv.count == 2 else { continue }
                    let k = kv[0].trimmingCharacters(in: .whitespaces).lowercased()
                    let v = kv[1].trimmingCharacters(in: .whitespaces)
                    if let svc = parseServiceGroup(k) {
                        perServicePolicies[svc] = v
                    }
                }
            }
            if let customAppArg = value(after: "--custom-app", in: args) {
                // Format: "Name|Policy|domain1,domain2|proc1,proc2"
                let parts = customAppArg.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                if !parts.isEmpty && !parts[0].isEmpty {
                    let appName = parts[0]
                    let appPol = parts.count > 1 && !parts[1].isEmpty ? parts[1] : policy
                    let appDoms = parts.count > 2
                        ? parts[2].split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        : MonitoredAppConfig.suggestedRuleDomains(forAppName: appName)
                    let appProcs = parts.count > 3
                        ? parts[3].split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        : [appName]
                    customApps.append(RuleGenerator.CustomAppRuleSpec(
                        appName: appName,
                        policy: appPol,
                        domains: appDoms,
                        processNames: appProcs
                    ))
                }
            }

            if services.isEmpty && customApps.isEmpty && !explicitNoServices {
                services = [.claude, .openai, .cursor]
            }

            generated = RuleGenerator.generate(
                format: format,
                services: services,
                policyName: policy,
                perServicePolicies: perServicePolicies,
                customApps: customApps,
                moduleName: moduleNameArg
            )
        }
        if let outPath = value(after: "--out", in: args) {
            let expanded = (outPath as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded)
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try generated.write(to: url, atomically: true, encoding: .utf8)
                return CLIExecutionResult(
                    exitCode: 0,
                    output: "  " + style.green("✓") + " 已生成 \(format.rawValue) 规则至 \(url.path)（\(generated.count) 字符）"
                )
            } catch {
                return CLIExecutionResult(exitCode: 1, output: "写入失败: \(error.localizedDescription)")
            }
        }
        return CLIExecutionResult(exitCode: 0, output: generated)
    }

    // MARK: - Live Route Verification, Node Geo Probe, and Shadowrocket Semi-Auto Add

    struct VerifyOutcome {
        let passed: Bool
        let message: String
        let structured: [String: Any]
    }

    static func inferredCountryHint(fromPolicyName name: String) -> String? {
        let upper = name.uppercased()
        if upper.contains("🇺🇸") || upper.contains("美国") || upper.contains("US") || upper.contains("USA")
            || upper.contains("SEA") || upper.contains("LAX") || upper.contains("SJC") || upper.contains("NYC") {
            return "US"
        }
        if upper.contains("🇯🇵") || upper.contains("日本") || upper.contains("JP") || upper.contains("NRT")
            || upper.contains("TYO") || upper.contains("OSA") {
            return "JP"
        }
        if upper.contains("🇸🇬") || upper.contains("新加坡") || upper.contains("SG") || upper.contains("SIN") {
            return "SG"
        }
        if upper.contains("🇬🇧") || upper.contains("英国") || upper.contains("UK") || upper.contains("LHR") {
            return "GB"
        }
        if upper.contains("🇭🇰") || upper.contains("香港") || upper.contains("HK") || upper.contains("HKG") {
            return "HK"
        }
        return nil
    }

    static func verifyAppRoute(
        appQuery: String? = nil,
        explicitURL: String? = nil,
        explicitCountries: String? = nil,
        explicitHost: String? = nil,
        explicitPort: Int? = nil
    ) -> VerifyOutcome {
        let settings = ConfigStore.load()
        let health = SystemCollectors.collectTunnelHealth(settings: settings)
        let app: MonitoredAppConfig? = appQuery.flatMap { q in
            findMonitoredAppIndex(query: q, in: settings.monitoredApps).map { settings.monitoredApps[$0] }
        }

        let resolved = app?.resolvedProxy(globalHost: health.detectedProxyHost, globalPort: health.detectedProxyPort)
            ?? (host: health.detectedProxyHost, port: health.detectedProxyPort)
        let host = (explicitHost?.isEmpty == false ? explicitHost! : resolved.host)
        let port = (explicitPort ?? 0) > 0 ? explicitPort! : resolved.port

        let rawURL: String = {
            if let explicitURL, !explicitURL.isEmpty { return explicitURL }
            if let app {
                let p = app.probeURL.trimmingCharacters(in: .whitespacesAndNewlines)
                if !p.isEmpty && p != "https://1.1.1.1/cdn-cgi/trace" {
                    return p
                }
                if app.customRuleDomains.contains(where: { $0.contains("youtube") || $0.contains("google") }) {
                    return "https://www.youtube.com/"
                }
                return p.isEmpty ? "https://1.1.1.1/cdn-cgi/trace" : p
            }
            return "https://speed.cloudflare.com/cdn-cgi/trace"
        }()
        let probeURL = rawURL.contains("://") ? rawURL : "https://\(rawURL)"
        let expectedCountries = (explicitCountries ?? app?.expectedCountries ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()

        let probe = SystemCollectors.probeExitIP(
            targetName: app?.name ?? "ProxyVerify",
            url: probeURL,
            proxyHost: host,
            proxyPort: port,
            expectedIP: nil,
            expectedCountry: expectedCountries.isEmpty ? nil : expectedCountries
        )

        let actualCountry = (probe.country ?? "").uppercased()
        let policyName = app?.customPolicyName ?? ""
        let policyHint = policyName.isEmpty ? nil : inferredCountryHint(fromPolicyName: policyName)

        let geoErr = expectedCountries.isEmpty
            ? nil
            : NetworkClassifier.evaluateGeoFence(
                expectedCountries: expectedCountries,
                expectedIPPrefix: app?.expectedIPPrefix ?? "",
                actualIP: probe.ip,
                actualCountry: probe.country
            )

        let nameMismatch: String? = {
            guard let hint = policyHint, !actualCountry.isEmpty, hint != actualCountry else { return nil }
            return "节点名称「\(policyName)」看似 \(hint)，但实测出口在 \(actualCountry)（节点名 ≠ 真实地理，或客户端尚未重载）"
        }()

        let passed = probe.error == nil && !actualCountry.isEmpty && geoErr == nil && nameMismatch == nil
        let msg: String = {
            if let err = probe.error {
                return "探测失败 (\(host):\(port) -> \(probeURL)): \(err)"
            }
            let summary = "实测出口 \(probe.ip ?? "-") (\(actualCountry)\(probe.colo.map { " / \($0)" } ?? "")) · \(probe.latencyMs ?? 0)ms [\(probeURL)]"
            if let geoErr {
                return "\(summary) — 未通过期望校验: \(geoErr)（客户端可能未重载配置，或所选节点出口不符）"
            }
            if let nameMismatch {
                return "\(summary) — \(nameMismatch)"
            }
            return summary
        }()

        let structured: [String: Any] = [
            "passed": passed,
            "app": app?.name ?? "",
            "policy": policyName,
            "proxy": "\(host):\(port)",
            "probeURL": probeURL,
            "expectedCountries": expectedCountries,
            "actualIP": probe.ip ?? "",
            "actualCountry": actualCountry,
            "colo": probe.colo ?? "",
            "latencyMs": probe.latencyMs as Any,
            "error": probe.error ?? "",
            "message": msg
        ]
        return VerifyOutcome(passed: passed, message: msg, structured: structured)
    }

    static func runVerifyCommand(args: [String], style: TerminalStyle = .plain()) -> CLIExecutionResult {
        if args.contains("--help") || args.contains("-h") {
            return CLIExecutionResult(
                exitCode: 0,
                output: "用法: ai-netguard verify [--app <应用名>] [--url <探测URL>] [--countries <US>] [--host 127.0.0.1] [--port 1087] [--json]"
            )
        }
        let asJSON = args.contains("--json")
        let outcome = verifyAppRoute(
            appQuery: value(after: "--app", in: args),
            explicitURL: value(after: "--url", in: args),
            explicitCountries: value(after: "--countries", in: args),
            explicitHost: value(after: "--host", in: args),
            explicitPort: value(after: "--port", in: args).flatMap(Int.init)
        )
        if asJSON {
            return CLIExecutionResult(exitCode: outcome.passed ? 0 : 2, output: prettyJSON(outcome.structured))
        }
        let prefix = outcome.passed ? style.green("✓ 实测通过: ") : style.red("✖ 实测未通过: ")
        return CLIExecutionResult(exitCode: outcome.passed ? 0 : 2, output: prefix + outcome.message)
    }

    static func runNodesCommand(args: [String], style: TerminalStyle = .plain()) -> CLIExecutionResult {
        if args.contains("--help") || args.contains("-h") {
            return CLIExecutionResult(
                exitCode: 0,
                output: "用法: ai-netguard nodes [--probe] [--port <端口>] [--json]\n  探测本地代理活跃出口与 Clash/Mihomo 控制器节点（提醒：节点名称 ≠ 真实出口地理，务必以实测 country/colo 为准）。"
            )
        }
        let asJSON = args.contains("--json")
        let doProbe = args.contains("--probe")
        let settings = ConfigStore.load()
        let health = SystemCollectors.collectTunnelHealth(settings: settings)

        // Probe local proxy ports (active detected port + any custom port argument)
        var portsToProbe: [Int] = []
        if let portArg = value(after: "--port", in: args) {
            for tok in portArg.split(separator: ",") {
                if let p = Int(tok.trimmingCharacters(in: .whitespaces)), p > 0, !portsToProbe.contains(p) {
                    portsToProbe.append(p)
                }
            }
        }
        if health.proxyPortOpen && !portsToProbe.contains(health.detectedProxyPort) {
            portsToProbe.insert(health.detectedProxyPort, at: 0)
        }

        var portProbes: [[String: Any]] = []
        for p in portsToProbe {
            let trace = SystemCollectors.probeExitIP(
                targetName: "Port:\(p)",
                url: "https://speed.cloudflare.com/cdn-cgi/trace",
                proxyHost: "127.0.0.1",
                proxyPort: p,
                expectedIP: nil,
                expectedCountry: nil
            )
            let quality = doProbe ? SystemCollectors.probeExitIPQuality(proxyHost: "127.0.0.1", proxyPort: p) : nil
            portProbes.append([
                "port": p,
                "ip": trace.ip ?? "",
                "country": trace.country ?? "",
                "colo": trace.colo ?? "",
                "latencyMs": trace.latencyMs as Any,
                "isp": quality?.isp ?? "",
                "isDatacenter": quality?.isHostingDatacenter as Any,
                "error": trace.error ?? ""
            ])
        }

        // Probe Clash / Mihomo external-controller API if running locally (non-TCC loopback)
        var controllerNodes: [[String: Any]] = []
        var controllerEndpoint: String? = nil
        for cPort in [9090, 9097, 9099, 54321] {
            let raw = SystemCollectors.runTool(
                "/usr/bin/curl",
                args: ["-sS", "--max-time", "1.5", "http://127.0.0.1:\(cPort)/proxies"],
                timeout: 2.0
            )
            if let data = raw.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let proxies = obj["proxies"] as? [String: [String: Any]] {
                controllerEndpoint = "http://127.0.0.1:\(cPort)"
                for (name, info) in proxies.sorted(by: { $0.key < $1.key }) {
                    let typeStr = (info["type"] as? String) ?? ""
                    let nowStr = (info["now"] as? String) ?? ""
                    if typeStr == "Selector" || typeStr == "URLTest" || typeStr == "Fallback" || !nowStr.isEmpty {
                        controllerNodes.append([
                            "name": name,
                            "type": typeStr,
                            "now": nowStr
                        ])
                    }
                }
                break
            }
        }

        let payload: [String: Any] = [
            "proxySource": health.detectedProxySource,
            "portProbes": portProbes,
            "controllerEndpoint": controllerEndpoint ?? "",
            "selectorGroups": controllerNodes,
            "warning": "节点名称仅作参考（部分线路名字标 US 实际出口可能在 JP/HK），请务必以实际出口 IP / country / colo 为准。"
        ]
        if asJSON {
            return CLIExecutionResult(exitCode: 0, output: prettyJSON(payload))
        }

        var lines: [String] = []
        lines.append("代理客户端: \(health.detectedProxySource)")
        for item in portProbes {
            let p = item["port"] as? Int ?? 0
            let ip = (item["ip"] as? String ?? "").isEmpty ? "离线" : (item["ip"] as? String ?? "")
            let c = item["country"] as? String ?? "-"
            let colo = item["colo"] as? String ?? "-"
            let isp = item["isp"] as? String ?? ""
            lines.append("  • 127.0.0.1:\(p) → \(ip) (\(c)/\(colo))\(isp.isEmpty ? "" : " · \(isp)")")
        }
        if !controllerNodes.isEmpty {
            lines.append("Clash/Mihomo 策略组 (\(controllerEndpoint ?? "")):")
            for g in controllerNodes.prefix(12) {
                lines.append("  • \(g["name"] ?? "") [\(g["type"] ?? "")] → 当前: \(g["now"] ?? "")")
            }
        } else {
            lines.append("说明: Shadowrocket 等沙盒客户端不暴露节点控制 API，可用 `ai-netguard verify --app <名称>` 实测规则生效后的真实出口。")
        }
        return CLIExecutionResult(exitCode: 0, output: lines.joined(separator: "\n"))
    }

    static func runShadowrocketCommand(args: [String], style: TerminalStyle = .plain()) -> CLIExecutionResult {
        let sub = args.first?.lowercased() ?? "help"
        let rest = Array(args.dropFirst())
        if sub == "--help" || sub == "-h" || sub == "help" {
            return CLIExecutionResult(
                exitCode: 0,
                output: """
                用法: ai-netguard shadowrocket add [选项]
                  安全生成全新完整 Shadowrocket .conf（自动修正 FINAL,,PROXY → FINAL,PROXY，绝不直写 iCloud .db），
                  并通过本地 127.0.0.1 临时 HTTP 服务触发 shadowrocket://config/add/ 半自动导入激活。
                  提示：仅用于从零生成一份全新完整配置；若为单个应用配置分流，请优先用独立模块
                        `ai-netguard rules --format shadowrocket --app "<应用名>"`，切勿覆盖用户当前主 .conf。
                  --base <基础.conf>     可选：基于现有导出的 .conf 文本合并（不可传入 Mobile Documents/*.db）
                  --policy <默认节点>    默认/兜底节点名（默认 PROXY）
                  --services <列表>      默认按 config.json 中已配置节点的内置服务；可传 none
                  --name <配置名>        生成文件名（默认用时间戳如 AINetGuard-131500.conf 避免同名弹窗）
                  --out <输出路径>       可选：同时将完整 .conf 保存到指定路径
                  --serve-seconds <秒>   本地 HTTP 等待拉取超时（默认 15 秒）
                  --dry-run              仅生成并打印/保存 .conf，不拉起 Shadowrocket URL scheme
                """
            )
        }
        guard sub == "add" || sub == "import" else {
            return CLIExecutionResult(exitCode: 1, output: "未知子命令: \(sub)（支持 ai-netguard shadowrocket add）")
        }

        if let basePath = value(after: "--base", in: rest) {
            let expandedBase = (basePath as NSString).expandingTildeInPath
            if expandedBase.contains("Mobile Documents") || expandedBase.lowercased().hasSuffix(".db") {
                return CLIExecutionResult(
                    exitCode: 1,
                    output: "✖ 安全拦截：禁止直接读写 iCloud 托管目录或 .db 数据库（易触发 iCloud 回滚/0 字节截断）。请先在 Shadowrocket 导出纯文本 .conf 后传入 --base，或省略 --base 生成独立配置。"
                )
            }
        }

        var ruleArgs = ["--format", "shadowrocket", "--include-apps"]
        if let pol = value(after: "--policy", in: rest) { ruleArgs += ["--policy", pol] }
        if let svcs = value(after: "--services", in: rest) { ruleArgs += ["--services", svcs] }
        if let sp = value(after: "--service-policy", in: rest) { ruleArgs += ["--service-policy", sp] }
        let rulesRes = runRulesCommand(args: ruleArgs, style: .plain())
        guard rulesRes.exitCode == 0 else { return rulesRes }

        var baseText: String? = nil
        if let basePath = value(after: "--base", in: rest) {
            let expanded = (basePath as NSString).expandingTildeInPath
            guard let content = try? String(contentsOfFile: expanded, encoding: .utf8) else {
                return CLIExecutionResult(exitCode: 1, output: "✖ 无法读取基础配置: \(expanded)")
            }
            baseText = content
        }

        let defaultFinal = value(after: "--policy", in: rest) ?? "PROXY"
        let fullConf = RuleGenerator.buildShadowrocketConf(
            baseConf: baseText,
            ruleBlock: rulesRes.output,
            defaultFinalPolicy: defaultFinal
        )

        if let outPath = value(after: "--out", in: rest) {
            let expanded = (outPath as NSString).expandingTildeInPath
            do {
                let url = URL(fileURLWithPath: expanded)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fullConf.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                return CLIExecutionResult(exitCode: 1, output: "✖ 写入失败: \(error.localizedDescription)")
            }
        }

        if rest.contains("--dry-run") {
            return CLIExecutionResult(exitCode: 0, output: fullConf)
        }

        let fmt = DateFormatter()
        fmt.dateFormat = "HHmmss"
        let rawName = value(after: "--name", in: rest) ?? "AINetGuard-\(fmt.string(from: Date())).conf"
        let fileName = rawName.hasSuffix(".conf") ? rawName : "\(rawName).conf"
        let serveSeconds = value(after: "--serve-seconds", in: rest).flatMap(Int.init) ?? 15

        let served = serveOnceOverLoopbackAndOpenShadowrocket(
            confText: fullConf,
            fileName: fileName,
            timeoutSeconds: max(5, min(60, serveSeconds))
        )
        if served.fetched {
            return CLIExecutionResult(
                exitCode: 0,
                output: style.green("✓ ") + "Shadowrocket 已拉取配置 \(fileName)（本地 HTTP \(served.urlString)）。建议紧接着运行 `ai-netguard verify` 验证出口国家是否生效。"
            )
        }
        return CLIExecutionResult(
            exitCode: 2,
            output: style.amber("⚠ ") + "已触发 \(served.schemeURL)，但在 \(serveSeconds)s 内未收到 Shadowrocket 拉取请求（可能触发了同名确认框或 Shadowrocket 未打开）。可改用 --out 保存后手动导入。"
        )
    }

    private static func serveOnceOverLoopbackAndOpenShadowrocket(
        confText: String,
        fileName: String,
        timeoutSeconds: Int
    ) -> (fetched: Bool, urlString: String, schemeURL: String) {
        let serverFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard serverFD >= 0 else {
            return (false, "", "")
        }
        defer { Darwin.close(serverFD) }

        var yes: Int32 = 1
        setsockopt(serverFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0 // ephemeral port
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindOk = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(serverFD, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindOk == 0, Darwin.listen(serverFD, 4) == 0 else {
            return (false, "", "")
        }

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let gotName = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.getsockname(serverFD, saPtr, &addrLen)
            }
        }
        guard gotName == 0 else { return (false, "", "") }
        let port = Int(UInt16(bigEndian: boundAddr.sin_port))
        let httpURL = "http://127.0.0.1:\(port)/\(fileName)"
        let schemeURL = "shadowrocket://config/add/\(httpURL)"

        // Non-blocking poll loop while waiting for Shadowrocket to GET the .conf
        let flags = fcntl(serverFD, F_GETFL, 0)
        _ = fcntl(serverFD, F_SETFL, flags | O_NONBLOCK)

        _ = SystemCollectors.runTool("/usr/bin/open", args: [schemeURL], timeout: 3.0)

        let bodyData = Data(confText.utf8)
        let header = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var responseData = Data(header.utf8)
        responseData.append(bodyData)

        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
        while Date() < deadline {
            var pfd = pollfd(fd: serverFD, events: Int16(POLLIN), revents: 0)
            let rc = Darwin.poll(&pfd, 1, 250)
            if rc > 0 && (pfd.revents & Int16(POLLIN)) != 0 {
                let clientFD = Darwin.accept(serverFD, nil, nil)
                if clientFD >= 0 {
                    var reqBuf = [UInt8](repeating: 0, count: 2048)
                    _ = Darwin.read(clientFD, &reqBuf, reqBuf.count)
                    responseData.withUnsafeBytes { rawPtr in
                        if let base = rawPtr.baseAddress {
                            _ = Darwin.send(clientFD, base, responseData.count, 0)
                        }
                    }
                    Darwin.close(clientFD)
                    return (true, httpURL, schemeURL)
                }
            }
        }
        return (false, httpURL, schemeURL)
    }

    static func dryRunOutput(asJSON: Bool, style: TerminalStyle = .auto()) -> CLIExecutionResult {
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

        var lines: [String] = []
        for step in report.steps {
            let mark = step.passed ? style.green("✓ PASS") : style.red("✖ FAIL")
            lines.append("\(mark)  \(style.bold(step.title))")
            lines.append("        \(step.detail)")
        }
        let card = TerminalUI.renderCard(
            title: "Kill Switch 沙盒演练",
            rightBadge: report.overallPassed ? style.boldGreen("全部通过") : style.boldRed("存在异常"),
            lines: lines,
            width: style.cardWidth,
            tone: report.overallPassed ? .green : .red,
            style: style
        )
        return CLIExecutionResult(exitCode: report.overallPassed ? 0 : 1, output: card)
    }

    static func runUpdateCommand(args: [String], style: TerminalStyle = .auto()) -> CLIExecutionResult {
        let checkOnly = args.contains("--check")
        let asJSON = args.contains("--json")
        let autoYes = args.contains("--yes") || args.contains("-y")

        let settings = ConfigStore.load()
        let includePrerelease = args.contains("--prerelease") || settings.receiveBetaUpdates
        let health = SystemCollectors.collectTunnelHealth(settings: settings)
        let proxyHost: String? = health.proxyPortOpen ? health.detectedProxyHost : nil
        let proxyPort: Int? = health.proxyPortOpen ? health.detectedProxyPort : nil

        let checkRes = UpdateManager.checkSync(
            includePrerelease: includePrerelease,
            proxyHost: proxyHost,
            proxyPort: proxyPort
        )

        switch checkRes {
        case .failure(let err):
            if asJSON {
                return CLIExecutionResult(
                    exitCode: 1,
                    output: prettyJSON([
                        "currentVersion": UpdateManager.currentVersion,
                        "error": err.localizedDescription
                    ])
                )
            }
            let card = TerminalUI.renderCard(
                title: "AI NetGuard 软件更新",
                rightBadge: style.red("检查失败"),
                lines: ["无法连接到 GitHub Releases: \(err.localizedDescription)"],
                width: style.cardWidth,
                tone: .red,
                style: style
            )
            return CLIExecutionResult(exitCode: 1, output: card)

        case .success(let info):
            guard let release = info.release else {
                if asJSON {
                    return CLIExecutionResult(
                        exitCode: 0,
                        output: prettyJSON(["currentVersion": info.current, "hasUpdate": false])
                    )
                }
                let card = TerminalUI.renderCard(
                    title: "AI NetGuard 软件更新",
                    rightBadge: style.green("已是最新 ✓"),
                    lines: ["当前版本 v\(info.current) 已是最新可用版本。"],
                    width: style.cardWidth,
                    tone: .green,
                    style: style
                )
                return CLIExecutionResult(exitCode: 0, output: card)
            }

            if !info.hasUpdate {
                if asJSON {
                    return CLIExecutionResult(
                        exitCode: 0,
                        output: prettyJSON([
                            "currentVersion": info.current,
                            "latestTag": release.tagName,
                            "latestVersion": release.version,
                            "hasUpdate": false,
                            "htmlURL": release.htmlURL.absoluteString
                        ])
                    )
                }
                let card = TerminalUI.renderCard(
                    title: "AI NetGuard 软件更新",
                    rightBadge: style.green("已是最新 ✓"),
                    lines: [
                        "\(style.dim("当前版本:")) v\(info.current)",
                        "\(style.dim("GitHub 最新:")) \(release.tagName)  (\(release.htmlURL.absoluteString))"
                    ],
                    width: style.cardWidth,
                    tone: .green,
                    style: style
                )
                return CLIExecutionResult(exitCode: 0, output: card)
            }

            if checkOnly {
                if asJSON {
                    return CLIExecutionResult(
                        exitCode: 0,
                        output: prettyJSON([
                            "currentVersion": info.current,
                            "latestTag": release.tagName,
                            "latestVersion": release.version,
                            "hasUpdate": true,
                            "prerelease": release.isPrerelease,
                            "assetName": release.asset?.name ?? "",
                            "sha256": release.asset?.sha256Digest ?? "",
                            "htmlURL": release.htmlURL.absoluteString,
                            "notes": release.body
                        ])
                    )
                }
                var lines: [String] = [
                    "\(style.dim("当前版本:")) v\(info.current)  →  \(style.boldBrand(release.tagName))",
                    "\(style.dim("安装产物:")) \(release.asset?.name ?? "仅源码包")",
                    "\(style.dim("发布页面:")) \(release.htmlURL.absoluteString)",
                    "",
                    "运行 \(style.brand("ai-netguard update --yes")) 一键下载校验并更新"
                ]
                if let sha = release.asset?.sha256Digest, !sha.isEmpty {
                    lines.insert("\(style.dim("SHA-256:"))  \(sha.prefix(24))…", at: 2)
                }
                let card = TerminalUI.renderCard(
                    title: "发现新版本 \(release.tagName)",
                    rightBadge: style.boldBrand(release.isPrerelease ? "Preview" : "Release"),
                    lines: lines,
                    width: style.cardWidth,
                    tone: .brand,
                    style: style
                )
                return CLIExecutionResult(exitCode: 0, output: card)
            }

            if !autoYes {
                if isatty(STDIN_FILENO) != 0 {
                    let prompt = "  发现新版本 \(release.tagName)（当前 v\(info.current)），是否下载校验并更新至 \(UpdateManager.resolveTargetAppURL().path)？ [y/N]: "
                    if let d = prompt.data(using: .utf8) { FileHandle.standardOutput.write(d) }
                    let ans = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                    guard ans == "y" || ans == "yes" else {
                        return CLIExecutionResult(exitCode: 0, output: "  已取消更新。")
                    }
                } else {
                    return CLIExecutionResult(exitCode: 1, output: "发现新版本 \(release.tagName)，非交互终端请附加 --yes 确认安装，或附加 --check 仅检查。")
                }
            }

            switch UpdateManager.installSync(
                release: release,
                proxyHost: proxyHost,
                proxyPort: proxyPort,
                restartAfterInstall: true
            ) {
            case .success(let msg):
                return CLIExecutionResult(exitCode: 0, output: asJSON ? prettyJSON(["updated": true, "version": release.tagName, "message": msg]) : "  " + style.green("✓ \(msg)"))
            case .failure(let err):
                return CLIExecutionResult(exitCode: 1, output: asJSON ? prettyJSON(["updated": false, "error": err.localizedDescription]) : "  " + style.red("✖ 更新失败: \(err.localizedDescription)"))
            }
        }
    }

    private static func value(after flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    static func parseServiceGroup(_ key: String) -> RuleServiceGroup? {
        switch key.lowercased() {
        case "claude", "anthropic": return .claude
        case "openai", "chatgpt": return .openai
        case "cursor": return .cursor
        case "grok", "xai": return .grok
        case "gemini", "antigravity": return .gemini
        default: return nil
        }
    }

    static func prettyJSON(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    private static func helpText(style: TerminalStyle) -> String {
        let rows: [[String]] = [
            [style.brand("ai-netguard"), "进入全屏实时交互终端看板 (tui / watch)"],
            [style.brand("ai-netguard setup claude"), "首次一键配置 Claude 防封环境（校验静态 ISP + 锁IP + 断网锁）"],
            [style.brand("ai-netguard status"), "输出代理、隧道、AI 进程表格 [--json] [--no-probe]"],
            [style.brand("ai-netguard audit"), "运行 6 项分级体检 [--fix [--yes|--dry-run]] [--json]"],
            [style.brand("ai-netguard fix <目标>"), "修复项: kill-switch | ip-lock | app-proxy | claude-cli | lock-exit | proxy | geo | all"],
            [style.brand("ai-netguard app <动作>"), "一步新增或分流任意应用: list | route --app ... --verify | remove"],
            [style.brand("ai-netguard verify"), "实测验证代理/应用规则真实出口地区 [--app ... --countries ...]"],
            [style.brand("ai-netguard nodes"), "探测本地代理出口地区与策略组（警示：节点名≠真实地理）"],
            [style.brand("ai-netguard shadowrocket add"), "安全生成完整 .conf 并经本地 HTTP + config/add 导入"],
            [style.brand("ai-netguard fix undo"), "撤销最近一次配置修改 [--list 查看历史]"],
            [style.brand("ai-netguard rules"), "生成 7 种客户端分流规则 [--help 查看全部参数]"],
            [style.brand("ai-netguard dry-run"), "执行无破坏 3 步断网保护沙盒演练 [--json]"],
            [style.brand("ai-netguard update"), "检查或一键更新 GitHub Releases [--check] [--yes] [--prerelease]"],
            [style.brand("ai-netguard mcp install"), "一键注册 MCP 到 --client claude|cursor|antigravity [--dry-run]"],
            [style.brand("ai-netguard mcp"), "启动 stdio MCP Server (JSON-RPC 2025-03-26)"]
        ]
        let card = TerminalUI.renderCard(
            title: "AI NetGuard CLI & MCP Server v\(version)",
            rightBadge: style.muted("全局参数: --color / --no-color"),
            lines: [
                "通过 \(style.brand("ai-netguard install-cli")) 安装到 ~/.local/bin/ai-netguard",
                "所有 `fix` / `audit --fix` / `mcp install` 在修改配置前均会自动备份并支持 `fix undo` 还原。"
            ],
            width: style.cardWidth,
            tone: .brand,
            style: style
        )
        let table = TerminalUI.renderTable(
            columns: [.init("命令"), .init("说明")],
            rows: rows,
            style: style
        )
        return card + "\n\n" + table
    }
}
