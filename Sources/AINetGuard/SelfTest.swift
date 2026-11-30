import Foundation

enum SelfTest {
    static func runAllTests() -> Bool {
        var allPassed = true
        allPassed = runClassifierTests() && allPassed
        allPassed = runGeoFenceTests() && allPassed
        allPassed = runExitIPDriftTests() && allPassed
        allPassed = runRuleGeneratorTests() && allPassed
        allPassed = runDryRunTests() && allPassed
        allPassed = runCLIMCPTests() && allPassed
        return allPassed
    }

    static func runClassifierTests() -> Bool {
        var health = TunnelHealth()
        health.proxyPortOpen = true
        health.shadowrocketTunnelUp = true
        health.shadowrocketInterface = "utun7"
        health.shadowrocketIPs = ["28.0.0.1"]
        health.aTrustTunnelUp = true
        health.aTrustInterface = "utun11"
        health.aTrustIPs = ["10.74.143.128"]
        health.tailscaleTunnelUp = true
        health.tailscaleInterface = "utun8"
        health.tailscaleIPs = ["100.96.187.25"]

        let cases: [(String, String, String, Int, RouteKind?)] = [
            ("proxyLock", "127.0.0.1", "127.0.0.1", 1087, .proxyLock),
            ("shadowrocketTUN", "28.0.0.1", "28.0.0.14", 443, .shadowrocketTUN),
            ("directLeak", "172.16.12.40", "160.79.104.10", 443, .directLeak),
            ("aTrust", "172.16.12.40", "198.18.1.5", 443, .aTrust),
            ("tailscale", "100.96.187.25", "100.100.101.73", 22, .tailscale),
            ("multicastNoise", "172.16.12.40", "224.0.0.251", 5353, nil),
            ("localIPC", "127.0.0.1", "127.0.0.1", 61482, .localIPC)
        ]

        var allPassed = true
        for (label, localIP, remoteIP, remotePort, expected) in cases {
            let actual = NetworkClassifier.classify(
                localIP: localIP,
                remoteIP: remoteIP,
                remotePort: remotePort,
                proxyHost: "127.0.0.1",
                proxyPort: 1087,
                tunnelHealth: health
            )
            if actual == expected {
                print("PASS [\(label)]: \(localIP) -> \(remoteIP):\(remotePort) => \(actual?.rawValue ?? "nil")")
            } else {
                print("FAIL [\(label)]: expected \(expected?.rawValue ?? "nil"), got \(actual?.rawValue ?? "nil")")
                allPassed = false
            }
        }
        return allPassed
    }

    static func runGeoFenceTests() -> Bool {
        let checks: [(String, String, String, String, String, Bool)] = [
            ("geoAllowJP", "JP", "", "198.51.100.42", "JP", true),
            ("geoAllowMulti", "US,SG", "", "1.2.3.4", "SG", true),
            ("geoBlockCN", "!CN,!HK", "", "198.51.100.42", "JP", true),
            ("geoRejectCN", "!CN,!HK", "", "114.114.114.114", "CN", false),
            ("geoRejectMismatch", "JP", "", "8.8.8.8", "US", false),
            ("geoPrefixOK", "JP", "198.51.100.", "198.51.100.42", "JP", true),
            ("geoPrefixFail", "JP", "198.51.100.", "104.16.1.1", "JP", false)
        ]

        var ok = true
        for (label, countries, prefix, ip, country, expectNil) in checks {
            let violation = NetworkClassifier.evaluateGeoFence(
                expectedCountries: countries,
                expectedIPPrefix: prefix,
                actualIP: ip,
                actualCountry: country
            )
            let isNil = (violation == nil)
            if isNil == expectNil {
                print("PASS [\(label)]: \(violation ?? "compliant")")
            } else {
                print("FAIL [\(label)]: unexpected \(violation ?? "nil")")
                ok = false
            }
        }
        return ok
    }

    static func runExitIPDriftTests() -> Bool {
        let cases: [(String, String, String?, String?, String?, Bool, Bool)] = [
            // (label, expectedIP, lastStable, actualIP, country, strictLock, expectDrift)
            ("driftSameCountryJP", "198.51.100.42", "198.51.100.42", "203.0.113.88", "JP", true, true),
            ("driftUnlockedIgnored", "198.51.100.42", "198.51.100.42", "203.0.113.88", "JP", false, false),
            ("driftExactMatch", "198.51.100.42", "198.51.100.42", "198.51.100.42", "JP", true, false),
            ("driftNoBaselineSuddenChange", "", "198.51.100.42", "203.0.113.99", "JP", true, true),
            ("driftNilTransient", "198.51.100.42", "198.51.100.42", nil, nil, true, false)
        ]

        var ok = true
        for (label, expIP, lastStable, actualIP, country, strict, expectDrift) in cases {
            let msg = NetworkClassifier.evaluateExitIPDrift(
                expectedExitIP: expIP,
                lastStableIP: lastStable,
                actualIP: actualIP,
                actualCountry: country,
                strictLockEnabled: strict
            )
            let triggered = (msg != nil)
            if triggered == expectDrift {
                print("PASS [\(label)]: \(msg ?? "stable")")
            } else {
                print("FAIL [\(label)]: expected drift=\(expectDrift), got \(msg ?? "nil")")
                ok = false
            }
        }
        return ok
    }

    static func runRuleGeneratorTests() -> Bool {
        var ok = true
        let services: Set<RuleServiceGroup> = [.claude, .openai, .cursor]
        for format in RuleClientFormat.allCases {
            let content = RuleGenerator.generate(format: format, services: services, policyName: "PROXY")
            if content.contains("claude.ai") && content.contains("PROXY") {
                print("PASS [rule-\(format.rawValue)]: \(content.count) chars")
            } else {
                print("FAIL [rule-\(format.rawValue)]")
                ok = false
            }
        }
        return ok
    }

    static func runDryRunTests() -> Bool {
        let settings = ConfigStore.defaultSettings()
        let health = TunnelHealth(detectedProxyHost: "127.0.0.1", detectedProxyPort: 1087, proxyPortOpen: true)
        let report = HealthAuditEngine.runKillSwitchDryRun(settings: settings, tunnelHealth: health)
        let step12Ok = report.steps.prefix(2).allSatisfy(\.passed)
        print("\(step12Ok ? "PASS" : "FAIL") [dryRun]: steps=\(report.steps.count) passed=\(report.steps.filter(\.passed).count)")
        return step12Ok
    }

    static func runCLIMCPTests() -> Bool {
        var ok = true

        let initResp = MCPServer.handleMessage(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [:]])
        let initResult = initResp?["result"] as? [String: Any]
        let serverInfo = initResult?["serverInfo"] as? [String: Any]
        if (serverInfo?["name"] as? String) == "ai-netguard" {
            print("PASS [mcp-initialize]: server=ai-netguard")
        } else {
            print("FAIL [mcp-initialize]")
            ok = false
        }

        let listResp = MCPServer.handleMessage(["jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": [:]])
        let listResult = listResp?["result"] as? [String: Any]
        let tools = (listResult?["tools"] as? [[String: Any]]) ?? []
        let names = Set(tools.compactMap { $0["name"] as? String })
        let expected: Set<String> = [
            "get_network_status", "run_health_audit", "apply_fix",
            "generate_proxy_rules", "run_kill_switch_dry_run",
            "get_config", "get_traffic_stats"
        ]
        if expected.isSubset(of: names) {
            print("PASS [mcp-tools-list]: count=\(names.count)")
        } else {
            print("FAIL [mcp-tools-list]: got \(names)")
            ok = false
        }

        let ruleCall = MCPServer.handleMessage([
            "jsonrpc": "2.0",
            "id": 3,
            "method": "tools/call",
            "params": [
                "name": "generate_proxy_rules",
                "arguments": ["format": "shadowrocket", "policy": "PROXY", "services": "claude"]
            ]
        ])
        let callRes = ruleCall?["result"] as? [String: Any]
        let contentArr = (callRes?["content"] as? [[String: Any]]) ?? []
        let ruleText = contentArr.first?["text"] as? String ?? ""
        if ruleText.contains("claude.ai") && (callRes?["isError"] as? Bool) == false {
            print("PASS [mcp-tool-rules]: \(ruleText.count) chars")
        } else {
            print("FAIL [mcp-tool-rules]")
            ok = false
        }

        let cliMatch = CLIRunner.shouldHandle(arguments: ["AINetGuard", "audit", "--json"])
            && CLIRunner.shouldHandle(arguments: ["AINetGuard", "mcp"])
            && !CLIRunner.shouldHandle(arguments: ["AINetGuard"])
            && !CLIRunner.shouldHandle(arguments: ["AINetGuard", "-psn_0_12345"])
        if cliMatch {
            print("PASS [cli-dispatch]: ok")
        } else {
            print("FAIL [cli-dispatch]")
            ok = false
        }

        let dummyReport = HealthAuditReport(
            score: 80,
            items: [
                HealthCheckItem(
                    id: "cli_bound",
                    title: "Claude CLI 代理死绑防漏",
                    detail: "未死绑",
                    guidance: "运行 fix claude-cli",
                    points: 0,
                    maxPoints: 15,
                    passed: false,
                    fixTitle: "一键死绑 CLI",
                    fixAction: .bindClaudeCLI,
                    secondaryTitle: nil,
                    secondaryAction: nil
                )
            ],
            auditedAt: Date()
        )
        let prompt = AgentPromptBuilder.auditFixPrompt(report: dummyReport, health: TunnelHealth(), settings: ConfigStore.defaultSettings())
        if prompt.contains("ai-netguard") && prompt.contains("fix claude-cli") {
            print("PASS [agent-prompt]: \(prompt.count) chars")
        } else {
            print("FAIL [agent-prompt]")
            ok = false
        }

        return ok
    }

    static func runLiveSnapshotDump() {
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
        let nettop = SystemCollectors.collectNettopBytes()
        let claudeProbe = SystemCollectors.probeExitIP(
            targetName: "Claude (claude.ai)",
            url: "https://claude.ai/cdn-cgi/trace",
            proxyHost: health.detectedProxyHost,
            proxyPort: health.detectedProxyPort,
            expectedIP: settings.expectedExitIP,
            expectedCountry: settings.expectedExitCountry
        )
        let sessionsSummary = AISessionLogScanner.scan()

        print("=== TUNNEL HEALTH ===")
        print("proxy: \(health.detectedProxyHost):\(health.detectedProxyPort) open=\(health.proxyPortOpen) source=\"\(health.detectedProxySource)\"")
        print("activeTunnels: \(health.activeTunnels.map { "\($0.label):\($0.interface)" })")
        print("claudeSettingsBound: \(health.claudeSettingsBound), baseURL: \(health.claudeBaseURL ?? "-")")
        print("=== CLAUDE EXIT PROBE ===")
        print("ip=\(claudeProbe.ip ?? "-") loc=\(claudeProbe.country ?? "-") colo=\(claudeProbe.colo ?? "-") latencyMs=\(claudeProbe.latencyMs ?? -1) match=\(String(describing: claudeProbe.matchesExpected)) err=\(claudeProbe.error ?? "-")")
        print("=== AI SESSIONS (7D) ===")
        print("todayTurns=\(sessionsSummary.todayTurns) weekTurns=\(sessionsSummary.weekTurns) todayTokens=\(sessionsSummary.todayTotalTokens) scannedFiles=\(sessionsSummary.scannedFiles)")
        print("=== MONITORED APPS ===")
        for app in settings.monitoredApps where app.enabled {
            let pids = pidToAppId.filter { $0.value == app.id }.map { $0.key }.sorted()
            let conns = connsByApp[app.id] ?? []
            let nonIPC = conns.filter { $0.routeKind != .localIPC }
            let totalIn = pids.reduce(UInt64(0)) { $0 + (nettop[$1]?.bytesIn ?? 0) }
            let totalOut = pids.reduce(UInt64(0)) { $0 + (nettop[$1]?.bytesOut ?? 0) }
            print("[\(app.name)] running=\(!pids.isEmpty) pids=\(pids.count) conns=\(nonIPC.count) in=\(ByteFormatter.total(totalIn)) out=\(ByteFormatter.total(totalOut))")
            for c in nonIPC.prefix(8) {
                print("  - \(c.processName)(\(c.pid)) \(c.proto) \(c.localEndpoint) -> \(c.remoteEndpoint) [\(c.routeKind.rawValue)]")
            }
        }
    }
}
