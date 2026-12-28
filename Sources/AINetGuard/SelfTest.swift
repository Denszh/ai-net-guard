import CoreGraphics
import Darwin
import Foundation

enum SelfTest {
    static func runAllTests() -> Bool {
        var allPassed = true
        allPassed = runClassifierTests() && allPassed
        allPassed = runRouteRoleTests() && allPassed
        allPassed = runGeoFenceTests() && allPassed
        allPassed = runExitIPDriftTests() && allPassed
        allPassed = runRuleGeneratorTests() && allPassed
        allPassed = runDryRunTests() && allPassed
        allPassed = runTerminalAndBackupTests() && allPassed
        allPassed = runUpdaterTests() && allPassed
        allPassed = runCLIMCPTests() && allPassed
        allPassed = runProxyControllerTests() && allPassed
        allPassed = runGuardProxyTests() && allPassed
        allPassed = runSessionScannerTests() && allPassed
        allPassed = runLocalizationTests() && allPassed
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
            ("fakeIP198FallbackWithTunnel", "172.16.12.40", "198.18.1.5", 443, .shadowrocketTUN),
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

    /// 按路由推导网卡角色：Clash TUN（198.18 fake-ip + 0/1、128.0/1 拆分路由）必须判为 VPN TUN，不能是内网。
    static func runRouteRoleTests() -> Bool {
        var allPassed = true
        func expect(_ label: String, _ ok: Bool) {
            print(ok ? "PASS [\(label)]" : "FAIL [\(label)]")
            if !ok { allPassed = false }
        }

        let table = """
        Destination        Gateway            Flags               Netif Expire
        default            172.16.100.254     UGScg                 en0
        default            link#36            UCSIg               utun4
        0/1                198.18.0.1         UGSc                utun9
        128.0/1            198.18.0.1         UGSc                utun9
        1                  link#40            UCS                 utun7
        2/7                link#40            UCS                 utun7
        4/6                link#40            UCS                 utun7
        8/5                link#40            UCS                 utun7
        16/4               link#40            UCS                 utun7
        32/3               link#40            UCS                 utun7
        64/2               link#40            UCS                 utun7
        128.0/1            link#40            UCS                 utun7
        10.74/16           10.74.17.108       UGSc               utun11
        100.64/10          link#36            UCSI                utun4
        """
        let routes = SystemCollectors.parseRoutingTable(table)
        expect("clashSplitRoutesFullTunnel", NetworkClassifier.isFullTunnel(routes: routes["utun9"] ?? []))
        expect("mihomoStairRoutesFullTunnel", NetworkClassifier.isFullTunnel(routes: routes["utun7"] ?? []))
        expect("corporateVPNIsSplit", !NetworkClassifier.isFullTunnel(routes: routes["utun11"] ?? []))
        expect("ifscopedDefaultIgnored", !NetworkClassifier.isFullTunnel(routes: routes["utun4"] ?? []))
        expect("parseShortDest", NetworkClassifier.parseRouteDestination("10.74.17") == IPv4Subnet(network: NetworkClassifier.ipv4(10, 74, 17, 0), prefixLength: 24))

        var health = TunnelHealth()
        health.shadowrocketTunnelUp = true
        health.localIPRoles = [
            "198.18.0.1": .fullTunnel,
            "10.74.17.108": .splitTunnel,
            "100.96.187.25": .mesh,
            "192.168.1.20": .physical
        ]
        health.localSubnets = [IPv4Subnet(network: NetworkClassifier.ipv4(192, 168, 1, 0), prefixLength: 24)]
        func route(_ local: String, _ remote: String) -> RouteKind? {
            NetworkClassifier.classify(localIP: local, remoteIP: remote, remotePort: 443,
                                       proxyHost: "127.0.0.1", proxyPort: 7897, tunnelHealth: health)
        }
        expect("clashTunFakeIPIsTUN", route("198.18.0.1", "198.18.3.7") == .shadowrocketTUN)
        expect("clashTunRealIPIsTUN", route("198.18.0.1", "160.79.104.10") == .shadowrocketTUN)
        expect("corporateVPNIsIntranet", route("10.74.17.108", "10.74.3.3") == .aTrust)
        expect("meshIsTailscale", route("100.96.187.25", "100.100.101.73") == .tailscale)
        expect("lanPeerIsIntranet", route("192.168.1.20", "192.168.1.1") == .aTrust)
        expect("physicalPublicIsLeak", route("192.168.1.20", "160.79.104.10") == .directLeak)
        // Clash Verge 服务模式：内核 verge-mihomo 以 root 运行，lsof 看不到，只能从 ps 识别
        let psLines = [
            "/Applications/Shadowrocket.app/Contents/MacOS/Shadowrocket",
            "/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo -d /Users/x/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev -f config.yaml",
            "/usr/bin/git stash list"
        ]
        let picked = SystemCollectors.pickRunningProxyApp(psArgsLines: psLines, portHint: 7897)
        expect("clashVergeRootCoreByPs", picked?.name == "Clash Verge")
        expect("crownCliByPs", SystemCollectors.pickRunningProxyApp(psArgsLines: ["/usr/local/bin/crown-cli --port 1235"], portHint: 1235)?.name == "Crown")
        expect("ignoreUnrelatedStash", SystemCollectors.pickRunningProxyApp(psArgsLines: ["/usr/bin/git stash list"], portHint: nil) == nil)
        // 端到端：用客户环境（Clash Verge TUN + Tailscale + Wi-Fi）的 ifconfig / netstat 快照走完整流程
        let clashIfconfig = """
        lo0: flags=8049<UP,LOOPBACK,RUNNING,MULTICAST> mtu 16384
        	inet 127.0.0.1 netmask 0xff000000
        en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
        	inet 192.168.31.20 netmask 0xffffff00 broadcast 192.168.31.255
        utun6: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1280
        	inet 100.101.7.9 --> 100.101.7.9 netmask 0xffffffff
        utun8: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 9000
        	inet 198.18.0.1 --> 198.18.0.1 netmask 0xfffffffc
        """
        let clashRoutes = """
        Routing tables

        Internet:
        Destination        Gateway            Flags               Netif Expire
        default            192.168.31.1       UGScg                 en0
        1                  198.18.0.2         UGSc                utun8
        2/7                198.18.0.2         UGSc                utun8
        4/6                198.18.0.2         UGSc                utun8
        8/5                198.18.0.2         UGSc                utun8
        16/4               198.18.0.2         UGSc                utun8
        32/3               198.18.0.2         UGSc                utun8
        64/2               198.18.0.2         UGSc                utun8
        100.64/10          link#25            UCSI                utun6
        128.0/1            198.18.0.2         UGSc                utun8
        192.168.31         link#14            UCS                   en0      !
        """
        var live = TunnelHealth()
        SystemCollectors.applyInterfaceRoles(ifconfigOut: clashIfconfig, routesOut: clashRoutes, to: &live)
        func liveRoute(_ local: String, _ remote: String) -> RouteKind? {
            NetworkClassifier.classify(localIP: local, remoteIP: remote, remotePort: 443,
                                       proxyHost: "127.0.0.1", proxyPort: 7897, tunnelHealth: live)
        }
        expect("e2eClashTunnelDetected", live.shadowrocketTunnelUp && live.shadowrocketInterface == "utun8")
        expect("e2eNoFakeIntranetTunnel", !live.aTrustTunnelUp)
        expect("e2eClaudeViaClashTUN", liveRoute("198.18.0.1", "198.18.0.42") == .shadowrocketTUN)
        expect("e2eClaudeViaProxyPort", liveRoute("127.0.0.1", "127.0.0.1") == nil || liveRoute("127.0.0.1", "127.0.0.1") == .localIPC)
        expect("e2eWifiLeakStillCaught", liveRoute("192.168.31.20", "160.79.104.10") == .directLeak)
        expect("e2eRouterIsLAN", liveRoute("192.168.31.20", "192.168.31.1") == .aTrust)
        expect("e2eTailscaleMesh", liveRoute("100.101.7.9", "100.120.224.18") == .tailscale)
        expect("benchmarkRangeOverPhysical", route("192.168.1.20", "198.18.1.5") == .aTrust)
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
        let services: Set<RuleServiceGroup> = [.claude, .openai, .cursor, .gemini]
        for format in RuleClientFormat.allCases {
            let content = RuleGenerator.generate(
                format: format,
                services: services,
                policyName: "PROXY",
                perServicePolicies: [.claude: "JP-ISP", .gemini: "US-Node"]
            )
            let hasRoutes = content.contains("claude.ai")
                && content.contains("cloudcode-pa.googleapis.com")
                && content.contains("speed.cloudflare.com")
                && content.contains("www.cloudflare.com")
                && content.contains("JP-ISP")
                && content.contains("US-Node")
                && content.contains("PROXY")
            var formatValid = hasRoutes
            if format == .singBox {
                if let data = content.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   obj["route"] != nil {
                    formatValid = formatValid && true
                } else {
                    formatValid = false
                }
            }
            if formatValid {
                print("PASS [rule-\(format.rawValue)]: \(content.count) chars")
            } else {
                print("FAIL [rule-\(format.rawValue)]")
                ok = false
            }
        }

        let customCfg = MonitoredAppConfig(
            id: "antigravity",
            name: "Antigravity",
            bundlePath: nil,
            processPatterns: [],
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            freezeOnExitIPChange: false,
            iconSymbol: "atom",
            expectedCountries: "US",
            customProxyHost: "127.0.0.1",
            customProxyPort: 7891,
            customPolicyName: "US-Node"
        )
        let resolvedCustom = customCfg.resolvedProxy(globalHost: "127.0.0.1", globalPort: 1087)
        let fallbackCfg = MonitoredAppConfig(
            id: "claude",
            name: "Claude",
            bundlePath: nil,
            processPatterns: [],
            enabled: true,
            isPriority: true,
            requireExplicitProxy: true,
            iconSymbol: "sparkles"
        )
        let resolvedFallback = fallbackCfg.resolvedProxy(globalHost: "127.0.0.1", globalPort: 1087)
        let defaultProbeOk = MonitoredAppConfig.defaultProbeURL(for: "antigravity") == "https://speed.cloudflare.com/cdn-cgi/trace"
            && MonitoredAppConfig.defaultProbeURL(for: "cursor") == "https://www.cloudflare.com/cdn-cgi/trace"
        let customSpec = RuleGenerator.CustomAppRuleSpec(
            appName: "Google Chrome",
            policy: "US-Node",
            domains: ["google.com", "googleapis.com"],
            processNames: ["Google Chrome"]
        )
        let clashCustom = RuleGenerator.generate(
            format: .clash,
            services: [.claude],
            policyName: "JP-ISP",
            customApps: [customSpec]
        )
        let singBoxCustom = RuleGenerator.generate(
            format: .singBox,
            services: [],
            policyName: "PROXY",
            customApps: [customSpec]
        )
        let srCustom = RuleGenerator.generate(
            format: .shadowrocket,
            services: [],
            policyName: "US-Node",
            customApps: [customSpec]
        )
        let customRulesOk = clashCustom.contains("PROCESS-NAME,Google Chrome,US-Node")
            && clashCustom.contains("DOMAIN-SUFFIX,google.com,US-Node")
            && singBoxCustom.contains("Google Chrome")
            && singBoxCustom.contains("google.com")
            && srCustom.contains("DOMAIN-SUFFIX,google.com,US-Node")
            && !srCustom.contains("PROCESS-NAME,Google Chrome")
        let inferredOk = MonitoredAppConfig.inferAppId(from: "Google Chrome", existingIds: []) == "google-chrome"
            && MonitoredAppConfig.suggestedRuleDomains(forAppName: "Google Chrome").contains("youtube.com")
            && MonitoredAppConfig.defaultProbeURL(for: "google-chrome") == "https://www.youtube.com/"
            && MonitoredAppConfig.defaultProbeURL(for: "E95F5E31-UUID", appName: "Google Chrome") == "https://www.youtube.com/"
        let splitAppNoCustomProbe = MonitoredAppConfig(
            id: "notion",
            name: "Notion",
            bundlePath: nil,
            processPatterns: [],
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            iconSymbol: "doc",
            expectedCountries: "US",
            probeURL: "https://1.1.1.1/cdn-cgi/trace",
            customPolicyName: "US-Node"
        )
        let chromeAppWithProbe = MonitoredAppConfig(
            id: "google-chrome",
            name: "Google Chrome",
            bundlePath: nil,
            processPatterns: [],
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            iconSymbol: "globe",
            expectedCountries: "US",
            probeURL: MonitoredAppConfig.defaultProbeURL(for: "google-chrome"),
            customPolicyName: "US-Node"
        )
        let probeScopeOk = !splitAppNoCustomProbe.probeReflectsAppExit && chromeAppWithProbe.probeReflectsAppExit
        let srMergedConf = RuleGenerator.buildShadowrocketConf(
            baseConf: "[General]\nbypass-system = true\n[Rule]\nDOMAIN,example.com,DIRECT\nFINAL,,PROXY\n",
            ruleBlock: srCustom,
            defaultFinalPolicy: "PROXY"
        )
        let srConfOk = srMergedConf.contains("DOMAIN-SUFFIX,google.com,US-Node")
            && srMergedConf.contains("FINAL,PROXY")
            && !srMergedConf.contains("FINAL,,PROXY")
        let glCode = SystemCollectors.extractRegionCodeFromBody(#"{"foo":1,"GL":"US","bar":2}"#)
        let regionOnlyGeoOk = NetworkClassifier.evaluateGeoFence(
            expectedCountries: "US",
            expectedIPPrefix: "",
            actualIP: nil,
            actualCountry: "US"
        ) == nil && NetworkClassifier.evaluateGeoFence(
            expectedCountries: "US",
            expectedIPPrefix: "",
            actualIP: nil,
            actualCountry: "JP"
        ) != nil
        let customModuleHeader = RuleGenerator.generate(
            format: .shadowrocket,
            services: [],
            policyName: "US-Node",
            customApps: [customSpec],
            moduleName: "AI NetGuard · Google Chrome"
        )
        let singleAppSr = RuleGenerator.generateSingleApp(
            format: .shadowrocket,
            app: chromeAppWithProbe,
            defaultPolicy: "PROXY"
        )
        let srHealth = TunnelHealth(detectedProxyHost: "127.0.0.1", detectedProxyPort: 1082, detectedProxySource: "Shadowrocket", proxyPortOpen: true)
        let srPrompt = AgentPromptBuilder.customAppRoutePrompt(
            appName: "Google Chrome",
            bundlePath: "/Applications/Google Chrome.app",
            policyName: "US-Node",
            countries: "US",
            domains: ["youtube.com", "google.com"],
            port: 0,
            health: srHealth
        )
        let srCliRes = CLIRunner.runRulesCommand(args: ["--format", "shadowrocket", "--app", "Google Chrome", "--policy", "US-Node"])
        let srModuleFirstOk = customModuleHeader.contains("#!name=AI NetGuard · Google Chrome")
            && singleAppSr.moduleName == "AI NetGuard · Google Chrome"
            && singleAppSr.rules.contains("#!name=AI NetGuard · Google Chrome")
            && singleAppSr.rules.contains("DOMAIN-SUFFIX,youtube.com,US-Node")
            && srPrompt.contains("单应用独立模块")
            && srPrompt.contains("主配置文件")
            && srPrompt.contains("rules --format shadowrocket --app")
            && srPrompt.contains("不要") && srPrompt.contains("shadowrocket add")
            && !srPrompt.contains("Main." + "conf")
            && srCliRes.exitCode == 0
            && srCliRes.output.contains("#!name=AI NetGuard · Google Chrome")
            && srCliRes.output.contains("DOMAIN-SUFFIX,youtube.com,US-Node")

        if resolvedCustom.port == 7891 && resolvedFallback.port == 1087 && !customCfg.freezeOnExitIPChange && fallbackCfg.freezeOnExitIPChange && defaultProbeOk && customRulesOk && inferredOk && probeScopeOk && srConfOk && glCode == "US" && regionOnlyGeoOk && srModuleFirstOk {
            print("PASS [per-app-config]: custom=:7891(US,no-lock), claude=:1087(ip-lock), customAppRules+srConf+srModuleFirst+regionGL=ok")
        } else {
            print("FAIL [per-app-config]: defaultProbeOk=\(defaultProbeOk) customRulesOk=\(customRulesOk) inferredOk=\(inferredOk) probeScopeOk=\(probeScopeOk) srConfOk=\(srConfOk) glCode=\(glCode ?? "nil") regionOnlyGeoOk=\(regionOnlyGeoOk) srModuleFirstOk=\(srModuleFirstOk)")
            ok = false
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

    static func runTerminalAndBackupTests() -> Bool {
        var ok = true

        // 1. TerminalUI width & ANSI stripping
        let colored = "\u{1B}[38;2;52;211;153m● 代理锁死\u{1B}[0m"
        let stripped = TerminalUI.stripANSI(colored)
        let w1 = TerminalUI.displayWidth("代理锁死")
        let w2 = TerminalUI.displayWidth(colored)
        let w3 = TerminalUI.displayWidth("Claude 4 pid")
        if stripped == "● 代理锁死" && w1 == 8 && w2 == 10 && w3 == 12 {
            print("PASS [terminal-width]: CJK/ANSI/symbol widths exact")
        } else {
            print("FAIL [terminal-width]: stripped='\(stripped)' w1=\(w1) w2=\(w2) w3=\(w3)")
            ok = false
        }

        let style = TerminalStyle.plain(columns: 84, rows: 24)
        let table = TerminalUI.renderTable(
            columns: [.init("应用"), .init("路由通道"), .init("连接", rightAligned: true)],
            rows: [
                ["Claude", "● 代理锁死", "12"],
                ["Gemini/Antigravity", "✖ 直连泄漏!", "3"]
            ],
            style: style
        )
        let tableWidths = Set(table.components(separatedBy: .newlines).map { TerminalUI.displayWidth($0) })
        let card = TerminalUI.renderCard(
            title: "测试卡片",
            rightBadge: "Grade A",
            lines: ["第一行中文与 English 混排", "第二行短文本"],
            width: 68,
            style: style
        )
        let cardWidths = Set(card.components(separatedBy: .newlines).map { TerminalUI.displayWidth($0) })
        if tableWidths.count == 1 && cardWidths.count == 1 && TerminalUI.gradeFor(score: 92).letter == "A" && TerminalUI.gradeFor(score: 55).letter == "D" {
            print("PASS [terminal-layout]: box table (\(tableWidths.first ?? 0) cols) & card (\(cardWidths.first ?? 0) cols) aligned")
        } else {
            print("FAIL [terminal-layout]: tableWidths=\(tableWidths) cardWidths=\(cardWidths)")
            ok = false
        }

        // 2. ConfigBackup snapshot & undoLast round-trip in isolated /tmp directory
        let tmpRoot = URL(fileURLWithPath: "/tmp/ainetguard-backup-test-\(UUID().uuidString)", isDirectory: true)
        let backupDir = tmpRoot.appendingPathComponent("backups", isDirectory: true)
        let existingFile = tmpRoot.appendingPathComponent("config.json")
        let newFile = tmpRoot.appendingPathComponent("created-later.json")
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        do {
            try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
            try Data("{\"v\":1}".utf8).write(to: existingFile)

            let snap = ConfigBackup.snapshot(reason: "selftest-mutation", paths: [existingFile, newFile], baseDir: backupDir)
            try Data("{\"v\":2}".utf8).write(to: existingFile)
            try Data("{\"temp\":true}".utf8).write(to: newFile)

            let undoRes = ConfigBackup.undoLast(baseDir: backupDir)
            let restoredText = try String(contentsOf: existingFile, encoding: .utf8)
            let newFileStillExists = FileManager.default.fileExists(atPath: newFile.path)

            if snap != nil,
               case .success = undoRes,
               restoredText == "{\"v\":1}",
               !newFileStillExists {
                print("PASS [config-backup-undo]: restored existing file & removed newly created file")
            } else {
                print("FAIL [config-backup-undo]: restored='\(restoredText)' newExists=\(newFileStillExists)")
                ok = false
            }
        } catch {
            print("FAIL [config-backup-undo]: \(error.localizedDescription)")
            ok = false
        }

        let dcQuality = SystemCollectors.classifyExitIPQuality(
            ip: "54.239.28.85",
            country: "US",
            city: "Ashburn",
            org: "Amazon Technologies Inc.",
            isp: "Amazon.com, Inc.",
            asn: "AS16509"
        )
        let cnQuality = SystemCollectors.classifyExitIPQuality(
            ip: "114.114.114.114",
            country: "CN",
            city: "Beijing",
            org: "China Telecom",
            isp: "Chinanet",
            asn: "AS4134"
        )
        let ispQuality = SystemCollectors.classifyExitIPQuality(
            ip: "198.51.100.42",
            country: "JP",
            city: "Tokyo",
            org: "Example Fiber Broadband",
            isp: "Example Telecom Co., Ltd.",
            asn: "AS64512"
        )
        if dcQuality.isHostingDatacenter && !dcQuality.isUnsupportedForClaude
            && cnQuality.isUnsupportedForClaude
            && !ispQuality.isHostingDatacenter && !ispQuality.isUnsupportedForClaude {
            print("PASS [exit-ip-quality]: dc=\(dcQuality.verdict), cn=\(cnQuality.verdict), isp=\(ispQuality.verdict)")
        } else {
            print("FAIL [exit-ip-quality]")
            ok = false
        }

        // DNS leak parsing tests
        let cnDNSJson = #"{"dns":{"ip":"120.222.32.86","geo":"China - China Mobile"},"edns":{"ip":"223.73.227.0","geo":"China - China Mobile"}}"#
        let twDNSJson = #"{"dns":{"ip":"2404:6800:4008:c02::129","geo":"Taiwan - Google LLC"}}"#
        let parsedCN = SystemCollectors.parseDNSLeakJSON(cnDNSJson, exitCountry: "TW")
        let parsedTW = SystemCollectors.parseDNSLeakJSON(twDNSJson, exitCountry: "TW")
        let combinedSafe = SystemCollectors.combineDNSLeakProbes(proxyResult: parsedTW, directResult: parsedTW)
        let combinedSplit = SystemCollectors.combineDNSLeakProbes(proxyResult: parsedTW, directResult: parsedCN)
        let combinedLeaked = SystemCollectors.combineDNSLeakProbes(proxyResult: parsedCN, directResult: parsedCN)
        let dnsParseOk = (parsedCN?.status == .leaked)
            && (parsedTW?.status == .safe)
            && (combinedSafe.status == .safe)
            && (combinedSplit.status == .splitRouting)
            && (combinedLeaked.status == .leaked)
            // L-113: 归因指向未带 no-resolve 的 IP 规则，而不是只提 GEOIP,CN（旧文案在旧代码上会让这条 FAIL）
            && combinedLeaked.detail.contains("重点检查排在它前面的 IP-CIDR")
            && !combinedLeaked.detail.contains("多因 GEOIP,CN 触发本地预解析")

        // Timezone consistency tests (+8 Shanghai vs +8 Taipei matches; -5 New_York vs +8 Taipei mismatches)
        let twQuality = SystemCollectors.classifyExitIPQuality(
            ip: "36.224.138.53",
            country: "TW",
            city: "Banqiao",
            org: "Chunghwa Telecom",
            isp: "HiNet",
            asn: "AS3462",
            timezone: "Asia/Taipei",
            timezoneOffsetSeconds: 8 * 3600
        )
        let shanghaiMatch = SystemCollectors.evaluateTimezoneMatch(
            localTimeZone: TimeZone(identifier: "Asia/Shanghai")!,
            exitQuality: twQuality,
            exitCountry: "TW"
        )
        let nyMismatch = SystemCollectors.evaluateTimezoneMatch(
            localTimeZone: TimeZone(identifier: "America/New_York")!,
            exitQuality: twQuality,
            exitCountry: "TW"
        )
        let tzMatchOk = shanghaiMatch.matched && !nyMismatch.matched

        // Audit scoring tests: advisory warnings do NOT reduce score below 100
        var fullSettings = ConfigStore.defaultSettings()
        fullSettings.expectedExitIP = "36.224.138.53"
        fullSettings.expectedExitCountry = "TW"
        var fullHealth = TunnelHealth()
        fullHealth.proxyPortOpen = true
        fullHealth.detectedProxyPort = 1082
        fullHealth.detectedProxySource = "系统代理 · Shadowrocket"
        fullHealth.detectedProxyAppName = "Shadowrocket"
        fullHealth.shadowrocketTunnelUp = true
        fullHealth.shadowrocketInterface = "utun6"
        fullHealth.claudeSettingsBound = true
        let twProbe = ExitProbeResult(targetName: "Claude", ip: "36.224.138.53", country: "TW", colo: "TPE", latencyMs: 40, error: nil, checkedAt: Date(), matchesExpected: true)
        let safeWebRTC = WebRTCProbeResult(status: .safeBlocked, stunExposedIP: nil, stunServer: nil, activeLeakApps: [], detail: "blocked", checkedAt: Date())
        let advAudit = HealthAuditEngine.runAudit(
            settings: fullSettings,
            tunnelHealth: fullHealth,
            snapshots: [],
            claudeProbe: twProbe,
            webRTCProbe: safeWebRTC,
            dnsLeakProbe: combinedLeaked,
            exitIPQuality: twQuality,
            localTimeZone: TimeZone(identifier: "America/New_York")!
        )
        let splitAudit = HealthAuditEngine.runAudit(
            settings: fullSettings,
            tunnelHealth: fullHealth,
            snapshots: [],
            claudeProbe: twProbe,
            webRTCProbe: safeWebRTC,
            dnsLeakProbe: combinedSplit,
            exitIPQuality: twQuality,
            localTimeZone: TimeZone(identifier: "Asia/Shanghai")!
        )
        let dnsItem = advAudit.items.first(where: { $0.id == "dns_leak" })
        let splitDnsItem = splitAudit.items.first(where: { $0.id == "dns_leak" })
        let tzItem = advAudit.items.first(where: { $0.id == "timezone_match" })
        let coreWithoutFW = advAudit.items.filter { !$0.isAdvisory && $0.id != "macos_firewall" }.allSatisfy(\.passed)
        let dnsGuidanceText = dnsItem?.guidance ?? ""
        let advAuditOk = coreWithoutFW
            && (dnsItem?.isAdvisory == true && dnsItem?.maxPoints == 0 && dnsItem?.passed == false)
            && (splitDnsItem?.isAdvisory == true && splitDnsItem?.maxPoints == 0 && splitDnsItem?.passed == true)
            && (tzItem?.isAdvisory == true && tzItem?.maxPoints == 0 && tzItem?.passed == false)
            && dnsGuidanceText.contains("Shadowrocket")
            && dnsGuidanceText.contains("no-resolve")
            && dnsGuidanceText.contains("内网")
            && dnsGuidanceText.contains("dns-direct-system")           // L-113: dns-direct-system 绕过 direct-dns-server
            && dnsGuidanceText.contains("国内 DoH")                     // 严格轨道改为国内 DoH
            && dnsGuidanceText.contains("8.8.8.8/1.1.1.1 常被封锁")    // 海外 DoH 在企业网会搞挂 DNS
            && (dnsItem?.detail ?? "").contains("补 no-resolve 本项才会变绿")   // 随机域名会撞上原有 IP 规则
            && dnsItem?.fixTitle == "为配置补 no-resolve"
            && dnsItem?.fixAction != .jumpToRules
            && (advAudit.score == 100 || advAudit.score == 90) // 100 if macOS firewall enabled on host, 90 if disabled

        if dnsParseOk && tzMatchOk && advAuditOk {
            print("PASS [dns+timezone-advisory]: dnsCN=leaked dnsTW=safe split=pass shanghai=ok ny=mismatch score=\(advAudit.score)")
        } else {
            print("FAIL [dns+timezone-advisory]: dnsParseOk=\(dnsParseOk) tzMatchOk=\(tzMatchOk) advAuditOk=\(advAuditOk) score=\(advAudit.score)")
            ok = false
        }

        return ok
    }

    static func runUpdaterTests() -> Bool {
        var ok = true

        let semverOk = UpdateManager.isNewerVersion("v1.2.1", than: "1.2.0")
            && UpdateManager.isNewerVersion("1.10.0", than: "1.2.9")
            && UpdateManager.isNewerVersion("1.2.0", than: "1.2.0-beta.1")
            && UpdateManager.isNewerVersion("1.2.0-beta.2", than: "1.2.0-beta.1")
            && !UpdateManager.isNewerVersion("v1.2.0", than: "1.2.0")
            && !UpdateManager.isNewerVersion("1.2.0-beta.1", than: "1.2.0")
        if semverOk {
            print("PASS [updater-semver]: comparisons exact")
        } else {
            print("FAIL [updater-semver]")
            ok = false
        }

        let sampleListJSON = """
        [
          {
            "tag_name": "v1.3.0-beta.1",
            "name": "AI NetGuard v1.3.0-beta.1",
            "prerelease": true,
            "draft": false,
            "html_url": "https://github.com/Denszh/ai-net-guard/releases/tag/v1.3.0-beta.1",
            "body": "Beta release",
            "assets": [
              {
                "name": "AINetGuard-v1.3.0-beta.1-macos-arm64.zip",
                "browser_download_url": "https://example.com/beta-arm64.zip",
                "size": 2048000,
                "digest": "sha256:deadbeef"
              }
            ]
          },
          {
            "tag_name": "v1.2.5",
            "name": "AI NetGuard v1.2.5",
            "prerelease": false,
            "draft": false,
            "html_url": "https://github.com/Denszh/ai-net-guard/releases/tag/v1.2.5",
            "body": "Stable release",
            "assets": [
              {
                "name": "AINetGuard-v1.2.5-macos-x64.zip",
                "browser_download_url": "https://example.com/stable-x64.zip",
                "size": 2000000
              },
              {
                "name": "AINetGuard-v1.2.5-macos-arm64.zip",
                "browser_download_url": "https://example.com/stable-arm64.zip",
                "size": 2100000,
                "digest": "sha256:0123456789abcdef"
              }
            ]
          }
        ]
        """
        let jsonData = Data(sampleListJSON.utf8)
        let stableParsed = UpdateManager.parseReleaseJSON(jsonData, includePrerelease: false)
        let betaParsed = UpdateManager.parseReleaseJSON(jsonData, includePrerelease: true)
        #if arch(arm64)
        let expectedStableAsset = "AINetGuard-v1.2.5-macos-arm64.zip"
        #else
        let expectedStableAsset = "AINetGuard-v1.2.5-macos-x64.zip"
        #endif
        if stableParsed?.tagName == "v1.2.5",
           stableParsed?.asset?.name == expectedStableAsset,
           betaParsed?.tagName == "v1.3.0-beta.1",
           betaParsed?.isPrerelease == true {
            print("PASS [updater-parse]: stable=\(stableParsed?.tagName ?? "-") beta=\(betaParsed?.tagName ?? "-")")
        } else {
            print("FAIL [updater-parse]: stable=\(stableParsed?.tagName ?? "nil") beta=\(betaParsed?.tagName ?? "nil")")
            ok = false
        }

        let releasesFixture: [UpdateReleaseInfo] = [
            UpdateReleaseInfo(
                tagName: "v1.3.12",
                version: "1.3.12",
                title: "AI NetGuard v1.3.12",
                body: """
                ### 新功能
                - 新增更新摘要与 GitHub Issue 反馈弹窗
                ### 修复
                - 修复状态栏折叠动画闪烁
                """,
                htmlURL: UpdateManager.releasesURL,
                isPrerelease: false,
                publishedAt: nil,
                asset: nil
            ),
            UpdateReleaseInfo(
                tagName: "v1.3.11",
                version: "1.3.11",
                title: "AI NetGuard v1.3.11",
                body: "## What's New in v1.3.11",
                htmlURL: UpdateManager.releasesURL,
                isPrerelease: false,
                publishedAt: nil,
                asset: nil
            ),
            UpdateReleaseInfo(
                tagName: "v1.3.10",
                version: "1.3.10",
                title: "AI NetGuard v1.3.10",
                body: "## What's New in v1.3.10\n- **In-App Quick Node Switching (换节点 / 改道)**: Quickly switch selector nodes.",
                htmlURL: UpdateManager.releasesURL,
                isPrerelease: false,
                publishedAt: nil,
                asset: nil
            )
        ]
        let clSummary = UpdateManager.buildChangelogSummary(
            currentVersion: "1.3.9",
            releases: releasesFixture,
            targetRelease: releasesFixture.first
        )
        let hasDynamicFeature = clSummary.items(for: .feature).contains { $0.version == "1.3.12" && $0.text.contains("GitHub Issue") }
        let hasDynamicFix = clSummary.items(for: .fix).contains { $0.version == "1.3.12" }
        let hasCurated1311 = clSummary.items.contains { $0.version == "1.3.11" && $0.text.contains("安全闸门") }
        let mixedBodyUsesCurated = clSummary.items.contains { $0.version == "1.3.10" && $0.text.contains("不用切去代理软件") }
            && !clSummary.items.contains { $0.text.contains("Quick Node Switching") }
        let issueURL = IssueFeedbackBuilder.buildIssueURL(
            kind: .bug,
            title: "测试反馈",
            detail: "IP 198.51.100.42 和 2001:db8::1234 异常",
            diagnostics: "exit=203.0.113.9"
        )
        let urlStr = issueURL.absoluteString
        let redactedOK = !urlStr.contains("198.51.100.42") && !urlStr.contains("2001%3Adb8") && !urlStr.contains("203.0.113.9")
        let emailIssueURL = IssueFeedbackBuilder.buildIssueURL(
            kind: .bug,
            title: "测试反馈",
            detail: "问题",
            diagnostics: nil,
            contactEmail: "user@example.com"
        )
        let emailDecoded = URLComponents(url: emailIssueURL, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "body" })?.value ?? ""
        let blankEmailURL = IssueFeedbackBuilder.buildIssueURL(
            kind: .bug,
            title: "测试反馈",
            detail: "问题",
            diagnostics: nil,
            contactEmail: "   "
        )
        let blankEmailDecoded = URLComponents(url: blankEmailURL, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "body" })?.value ?? ""
        let emailOK = emailDecoded.contains("## 联系邮箱\nuser@example.com")
            && !blankEmailDecoded.contains("联系邮箱")
            && L10n.enTable["联系邮箱（选填）"] == "Contact Email (Optional)"
        if clSummary.versionCount == 3,
           clSummary.versionRangeText == "v1.3.10 – v1.3.12",
           hasDynamicFeature,
           hasDynamicFix,
           hasCurated1311,
           mixedBodyUsesCurated,
           urlStr.hasPrefix("https://github.com/Denszh/ai-net-guard/issues/new?"),
           urlStr.contains("bug"),
           redactedOK,
           emailOK {
            print("PASS [updater-changelog+issue]: count=\(clSummary.versionCount) range=\(clSummary.versionRangeText) curatedFallback=\(mixedBodyUsesCurated) redacted=\(redactedOK) email=\(emailOK)")
        } else {
            print("FAIL [updater-changelog+issue]: count=\(clSummary.versionCount) range=\(clSummary.versionRangeText) curatedFallback=\(mixedBodyUsesCurated) redacted=\(redactedOK) email=\(emailOK)")
            ok = false
        }

        // Updater 403 rate-limit fallback via GitHub web redirect (L-111)
        let parsedRedir = UpdateManager.parseReleaseFromRedirectLocation("https://github.com/Denszh/ai-net-guard/releases/tag/v1.9.9?foo=1")
        let redirParseOK = parsedRedir?.version == "1.9.9"
            && parsedRedir?.tagName == "v1.9.9"
            && (parsedRedir?.asset?.downloadURL.absoluteString.contains("AINetGuard-v1.9.9-macos-") ?? false)

        var fallbackStableOK = false
        var fallbackBetaOK = false
        let mockSock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        if mockSock >= 0 {
            var yes: Int32 = 1
            setsockopt(mockSock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            addr.sin_port = 0
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(mockSock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if bound == 0 && Darwin.listen(mockSock, 8) == 0 {
                var boundAddr = sockaddr_in()
                var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                _ = withUnsafeMutablePointer(to: &boundAddr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.getsockname(mockSock, $0, &addrLen)
                    }
                }
                let mockPort = Int(UInt16(bigEndian: boundAddr.sin_port))
                let serverReady = DispatchSemaphore(value: 0)
                let serverThread = Thread {
                    serverReady.signal()
                    for _ in 0..<6 {
                        let client = Darwin.accept(mockSock, nil, nil)
                        if client < 0 { break }
                        var buf = [UInt8](repeating: 0, count: 2048)
                        let n = Darwin.recv(client, &buf, buf.count, 0)
                        let req = n > 0 ? String(decoding: buf.prefix(n), as: UTF8.self) : ""
                        let resp: String
                        if req.hasPrefix("GET /Denszh/ai-net-guard/releases/latest") {
                            resp = "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:\(mockPort)/Denszh/ai-net-guard/releases/tag/v1.9.9\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                        } else {
                            resp = "HTTP/1.1 403 Forbidden\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
                        }
                        let bytes = Array(resp.utf8)
                        _ = bytes.withUnsafeBytes { Darwin.send(client, $0.baseAddress!, bytes.count, 0) }
                        Darwin.close(client)
                    }
                }
                serverThread.start()
                serverReady.wait()
                let baseURL = "http://127.0.0.1:\(mockPort)"
                if case .success(let list) = UpdateManager.fetchReleasesSync(
                    includePrerelease: false,
                    proxyHost: nil,
                    proxyPort: nil,
                    apiBase: baseURL,
                    webBase: baseURL
                ), let rel = list.first, rel.version == "1.9.9",
                   (rel.asset?.downloadURL.absoluteString.contains("AINetGuard-v1.9.9-macos-") ?? false) {
                    fallbackStableOK = true
                }
                if case .success(let list) = UpdateManager.fetchReleasesSync(
                    includePrerelease: true,
                    proxyHost: nil,
                    proxyPort: nil,
                    apiBase: baseURL,
                    webBase: baseURL
                ), let rel = list.first, rel.version == "1.9.9",
                   (rel.asset?.downloadURL.absoluteString.contains("AINetGuard-v1.9.9-macos-") ?? false) {
                    fallbackBetaOK = true
                }
            }
            Darwin.close(mockSock)
        }
        if redirParseOK && fallbackStableOK && fallbackBetaOK {
            print("PASS [updater-403-web-fallback]: redirParse=true stable=true beta=true")
        } else {
            print("FAIL [updater-403-web-fallback]: redirParse=\(redirParseOK) stable=\(fallbackStableOK) beta=\(fallbackBetaOK)")
            ok = false
        }

        // AppSettings backward compatibility: autoDownloadUpdates & onboarding fields
        let legacySettingsJSON = Data(#"{"autoDetectProxy":true,"proxyHost":"127.0.0.1","proxyPort":7897}"#.utf8)
        let decodedSettings = try? JSONDecoder().decode(AppSettings.self, from: legacySettingsJSON)
        if decodedSettings?.autoDownloadUpdates == true,
           decodedSettings?.onboardingCompleted == false,
           decodedSettings?.onboardingExitIPChoice == .unset,
           decodedSettings?.preferredProxyNodeName == "",
           decodedSettings?.isExistingConfiguredUser == false {
            print("PASS [settings-autoDownload+onboarding-default]: defaults exact")
        } else {
            print("FAIL [settings-autoDownload+onboarding-default]")
            ok = false
        }

        // Non-Claude audit normalization: disabling Claude omits cli_bound and normalizes max score to 100
        var nonClaudeSettings = ConfigStore.defaultSettings()
        nonClaudeSettings.expectedExitIP = "36.224.138.53"
        nonClaudeSettings.expectedExitCountry = "TW"
        for idx in nonClaudeSettings.monitoredApps.indices where nonClaudeSettings.monitoredApps[idx].id == "claude" {
            nonClaudeSettings.monitoredApps[idx].enabled = false
        }
        var ncHealth = TunnelHealth()
        ncHealth.proxyPortOpen = true
        ncHealth.detectedProxyPort = 7897
        ncHealth.shadowrocketTunnelUp = true
        ncHealth.claudeSettingsBound = false
        let ncProbe = ExitProbeResult(targetName: "OpenAI", ip: "36.224.138.53", country: "TW", colo: "TPE", latencyMs: 35, error: nil, checkedAt: Date(), matchesExpected: true)
        let ncAudit = HealthAuditEngine.runAudit(
            settings: nonClaudeSettings,
            tunnelHealth: ncHealth,
            snapshots: [],
            claudeProbe: ncProbe
        )
        let ncCoreSum = ncAudit.items.filter { !$0.isAdvisory }.reduce(0) { $0 + $1.maxPoints }
        let ncNoCliItem = !ncAudit.items.contains(where: { $0.id == "cli_bound" })
        if !nonClaudeSettings.hasClaudeEnabled && ncNoCliItem && ncCoreSum == 100 {
            print("PASS [non-claude-audit-normalization]: 6 core items sum=\(ncCoreSum) score=\(ncAudit.score)")
        } else {
            print("FAIL [non-claude-audit-normalization]: hasClaude=\(nonClaudeSettings.hasClaudeEnabled) noCli=\(ncNoCliItem) sum=\(ncCoreSum)")
            ok = false
        }

        // StarPromptPolicy gating
        let now = Date()
        let recent = now.addingTimeInterval(-3600)
        let oldFirst = now.addingTimeInterval(-72 * 3600)
        let starFirstLaunchHidden = !StarPromptPolicy.shouldShow(
            launchCount: 1, firstLaunchAt: recent, now: now, healthScore: 95,
            hasLeak: false, isStarred: false, isDismissedForever: false, snoozedUntil: nil
        )
        let starLeakHidden = !StarPromptPolicy.shouldShow(
            launchCount: 5, firstLaunchAt: oldFirst, now: now, healthScore: 95,
            hasLeak: true, isStarred: false, isDismissedForever: false, snoozedUntil: nil
        )
        let starEligible = StarPromptPolicy.shouldShow(
            launchCount: 3, firstLaunchAt: recent, now: now, healthScore: 85,
            hasLeak: false, isStarred: false, isDismissedForever: false, snoozedUntil: nil
        )
        let starSnoozedHidden = !StarPromptPolicy.shouldShow(
            launchCount: 5, firstLaunchAt: oldFirst, now: now, healthScore: 95,
            hasLeak: false, isStarred: false, isDismissedForever: false, snoozedUntil: now.addingTimeInterval(3600)
        )
        let starDismissedHidden = !StarPromptPolicy.shouldShow(
            launchCount: 5, firstLaunchAt: oldFirst, now: now, healthScore: 95,
            hasLeak: false, isStarred: false, isDismissedForever: true, snoozedUntil: nil
        )
        let starStarredHidden = !StarPromptPolicy.shouldShow(
            launchCount: 5, firstLaunchAt: oldFirst, now: now, healthScore: 95,
            hasLeak: false, isStarred: true, isDismissedForever: false, snoozedUntil: nil
        )
        let ghStarOk = GitHubCLIStarrer.isStarAccepted(stdout: "HTTP/2.0 204 No Content\r\n")
            && GitHubCLIStarrer.isStarAccepted(stdout: "HTTP/1.1 204 No Content\n")
            && !GitHubCLIStarrer.isStarAccepted(stdout: "HTTP/2.0 401 Unauthorized\n")
            && !GitHubCLIStarrer.isStarAccepted(stdout: "")
            && !GitHubCLIStarrer.isStarAccepted(stdout: "HTTP/2.0 200 OK\n")

        if starFirstLaunchHidden && starLeakHidden && starEligible && starSnoozedHidden && starDismissedHidden && starStarredHidden && ghStarOk {
            print("PASS [star-prompt-policy]: all gating conditions + gh-cli 204 verified")
        } else {
            print("FAIL [star-prompt-policy]")
            ok = false
        }

        return ok
    }

    static func runCLIMCPTests() -> Bool {
        var ok = true

        let initResp = MCPServer.handleMessage(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [:]])
        let initResult = initResp?["result"] as? [String: Any]
        let serverInfo = initResult?["serverInfo"] as? [String: Any]
        let instructions = initResult?["instructions"] as? String ?? ""
        if (serverInfo?["name"] as? String) == "ai-netguard"
            && instructions.contains("setup_claude_guard")
            && (initResult?["protocolVersion"] as? String) == "2025-03-26" {
            print("PASS [mcp-initialize]: server=ai-netguard protocol=2025-03-26")
        } else {
            print("FAIL [mcp-initialize]")
            ok = false
        }

        let listResp = MCPServer.handleMessage(["jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": [:]])
        let listResult = listResp?["result"] as? [String: Any]
        let tools = (listResult?["tools"] as? [[String: Any]]) ?? []
        let names = Set(tools.compactMap { $0["name"] as? String })
        let expected: Set<String> = [
            "setup_claude_guard", "manage_app", "verify_route", "list_proxy_nodes",
            "get_network_status", "run_health_audit", "apply_fix", "undo_last_fix",
            "generate_proxy_rules", "run_kill_switch_dry_run",
            "get_config", "get_traffic_stats"
        ]
        let annotationsOK = tools.allSatisfy { ($0["annotations"] as? [String: Any])?["readOnlyHint"] is Bool }
        if expected.isSubset(of: names) && annotationsOK {
            print("PASS [mcp-tools-list]: count=\(names.count) annotations=ok")
        } else {
            print("FAIL [mcp-tools-list]: got \(names) annotationsOK=\(annotationsOK)")
            ok = false
        }

        let setupCall = MCPServer.handleMessage([
            "jsonrpc": "2.0",
            "id": 25,
            "method": "tools/call",
            "params": [
                "name": "setup_claude_guard",
                "arguments": ["dry_run": true, "probe_exit": false, "policy": "PROXY"]
            ]
        ])
        let setupRes = setupCall?["result"] as? [String: Any]
        let setupStructured = setupRes?["structuredContent"] as? [String: Any]
        let setupSteps = (setupStructured?["appliedSteps"] as? [String]) ?? []
        if (setupRes?["isError"] as? Bool) == false
            && (setupStructured?["dryRun"] as? Bool) == true
            && ((setupStructured?["exitCountry"] as? String) ?? "").isEmpty
            && !setupSteps.contains(where: { $0.contains("[JP]") }) {
            print("PASS [mcp-tool-setup-claude]: dryRun ok")
        } else {
            print("FAIL [mcp-tool-setup-claude]")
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
        let ruleStructured = callRes?["structuredContent"] as? [String: Any]
        if ruleText.contains("claude.ai") && (callRes?["isError"] as? Bool) == false && (ruleStructured?["format"] as? String) == "shadowrocket" {
            print("PASS [mcp-tool-rules]: \(ruleText.count) chars + structuredContent")
        } else {
            print("FAIL [mcp-tool-rules]")
            ok = false
        }

        let statusCall = MCPServer.handleMessage([
            "jsonrpc": "2.0",
            "id": 4,
            "method": "tools/call",
            "params": [
                "name": "get_network_status",
                "arguments": ["probe_exit": false]
            ]
        ])
        let statusRes = statusCall?["result"] as? [String: Any]
        let statusMD = ((statusRes?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        let statusStructured = statusRes?["structuredContent"] as? [String: Any]
        if statusMD.contains("AI NetGuard Network Status") && statusStructured?["apps"] != nil {
            print("PASS [mcp-tool-status]: markdown + structuredContent")
        } else {
            print("FAIL [mcp-tool-status]")
            ok = false
        }

        let cliMatch = CLIRunner.shouldHandle(arguments: ["AINetGuard", "audit", "--json"])
            && CLIRunner.shouldHandle(arguments: ["AINetGuard", "setup", "claude"])
            && CLIRunner.shouldHandle(arguments: ["AINetGuard", "app", "route"])
            && CLIRunner.shouldHandle(arguments: ["AINetGuard", "verify"])
            && CLIRunner.shouldHandle(arguments: ["AINetGuard", "nodes"])
            && CLIRunner.shouldHandle(arguments: ["AINetGuard", "shadowrocket", "add"])
            && CLIRunner.shouldHandle(arguments: ["AINetGuard", "update", "--check"])
            && CLIRunner.shouldHandle(arguments: ["AINetGuard", "mcp"])
            && CLIRunner.shouldHandle(arguments: ["ai-netguard"])
            && CLIRunner.shouldHandle(arguments: ["AINetGuard", "tui"])
            && !CLIRunner.shouldHandle(arguments: ["AINetGuard"])
            && !CLIRunner.shouldHandle(arguments: ["AINetGuard", "-psn_0_12345"])
        let rulesHelpCmd = CLIRunner.runRulesCommand(args: ["--help"])
        let srDbBlock = CLIRunner.runShadowrocketCommand(args: ["add", "--base", "~/Library/Mobile Documents/iCloud/Main.db"])
        let hintCheck = CLIRunner.inferredCountryHint(fromPolicyName: "US-IEPL-01") == "US"
            && CLIRunner.inferredCountryHint(fromPolicyName: "JP-NRT-01") == "JP"
        let dryAppUpsert = CLIRunner.upsertMonitoredApp(
            CLIRunner.AppRouteRequest(
                appQuery: "Google Chrome",
                policy: "US-Node",
                countries: "us",
                killSwitch: true
            ),
            installedApps: [InstalledAppInfo(name: "Google Chrome", bundlePath: "/Applications/Google Chrome.app")],
            saveChanges: false
        )
        let customRuleCmd = CLIRunner.runRulesCommand(
            args: ["--format", "clash", "--services", "none", "--custom-app", "Google Chrome|US-Node|google.com,googleapis.com|Google Chrome"]
        )
        let appDict = dryAppUpsert.structured["app"] as? [String: Any]
        let appUpsertOk = dryAppUpsert.exitCode == 0
            && (appDict?["expectedCountries"] as? String) == "US"
            && (appDict?["customPolicyName"] as? String) == "US-Node"
            && ((appDict?["customRuleDomains"] as? [String])?.contains("google.com") ?? false)
            && customRuleCmd.exitCode == 0
            && customRuleCmd.output.contains("PROCESS-NAME,Google Chrome,US-Node")
            && rulesHelpCmd.exitCode == 0 && rulesHelpCmd.output.contains("--include-apps")
            && srDbBlock.exitCode == 1 && srDbBlock.output.contains("iCloud")
            && hintCheck
        let renderedStatus = CLIRunner.statusOutput(asJSON: false, probeExit: false, style: .plain())
        let (renderedAudit, _) = CLIRunner.auditOutput(asJSON: false, probeExit: false, style: .plain())
        let dryFix = CLIRunner.runInteractiveAuditFix(args: ["--dry-run", "--no-probe"], style: .plain())
        let drySetup = CLIRunner.runSetupCommand(args: ["claude", "--dry-run", "--no-probe", "--json"], style: .plain())
        if cliMatch && appUpsertOk && renderedStatus.contains("┌") && renderedAudit.contains("Grade ") && dryFix.exitCode == 0 && drySetup.exitCode == 0 && drySetup.output.contains("\"dryRun\" : true") {
            print("PASS [cli-dispatch]: ok")
        } else {
            print("FAIL [cli-dispatch]: cliMatch=\(cliMatch) appUpsertOk=\(appUpsertOk) dryExit=\(dryFix.exitCode) drySetup=\(drySetup.exitCode)")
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
        let onboardingPrompt = AgentPromptBuilder.claudeOnboardingPrompt(health: TunnelHealth(), settings: ConfigStore.defaultSettings(), probe: nil)
        let customRoutePrompt = AgentPromptBuilder.customAppRoutePrompt(appName: "Google Chrome", policyName: "US-Node", countries: "US", health: TunnelHealth())
        if prompt.contains("ai-netguard") && prompt.contains("fix claude-cli") && onboardingPrompt.contains("setup claude") && onboardingPrompt.contains("ISP") && customRoutePrompt.contains("app route") && customRoutePrompt.contains("manage_app") && customRoutePrompt.contains("US-Node") {
            print("PASS [agent-prompt]: \(prompt.count)+\(onboardingPrompt.count)+\(customRoutePrompt.count) chars")
        } else {
            print("FAIL [agent-prompt]")
            ok = false
        }

        let cal = Calendar(identifier: .gregorian)
        let d0 = cal.date(from: DateComponents(year: 2026, month: 12, day: 1))!
        let d1 = cal.date(from: DateComponents(year: 2026, month: 12, day: 2))!
        let d2 = cal.date(from: DateComponents(year: 2026, month: 12, day: 3))!
        let k0 = StatsStore.dateKey(for: d0)
        let k1 = StatsStore.dateKey(for: d1)
        let k2 = StatsStore.dateKey(for: d2)
        let mockStats: [String: DailyStatsRecord] = [
            k0: DailyStatsRecord(dateKey: k0, totalBytesIn: 100, totalBytesOut: 50),
            k2: DailyStatsRecord(dateKey: k2, totalBytesIn: 200, totalBytesOut: 100)
        ]
        let forwardSeries = StatsStore.dateRangeSeries(from: mockStats, startDate: d0, endDate: d2)
        let swappedSeries = StatsStore.dateRangeSeries(from: mockStats, startDate: d2, endDate: d0)
        let aiMock = AISessionSummary(
            todayTurns: 2,
            weekTurns: 5,
            todaySessions: 1,
            weekSessions: 2,
            todayInputTokens: 100,
            todayOutputTokens: 50,
            todayCacheReadTokens: 0,
            weekTotalTokens: 450,
            lastActiveModel: "claude",
            scannedFiles: 2,
            dailyBuckets: [
                k0: AIDailySessionBucket(turns: 3, sessionKeys: ["s1", "shared"], totalTokens: 300),
                k2: AIDailySessionBucket(turns: 2, sessionKeys: ["shared"], totalTokens: 150)
            ]
        )
        let aiAgg = aiMock.aggregate(forDateKeys: [k0, k1, k2])
        if forwardSeries.map(\.dateKey) == [k0, k1, k2]
            && swappedSeries == forwardSeries
            && forwardSeries[1].totalBytes == 0
            && forwardSeries.reduce(UInt64(0), { $0 + $1.totalBytes }) == 450
            && aiAgg.turns == 5
            && aiAgg.sessions == 2
            && aiAgg.totalTokens == 450 {
            print("PASS [stats-date-range]: series=3days swapped=true dedupSessions=2")
        } else {
            print("FAIL [stats-date-range]")
            ok = false
        }

        let panelBounds = NSRect(x: 0, y: 0, width: 428, height: 590)
        let detectCenter = GlassPanelResizeEdge.detect(at: NSPoint(x: 200, y: 300), in: panelBounds)
        let detectLeft = GlassPanelResizeEdge.detect(at: NSPoint(x: 3, y: 300), in: panelBounds)
        let detectRight = GlassPanelResizeEdge.detect(at: NSPoint(x: 425, y: 300), in: panelBounds)
        let detectBottom = GlassPanelResizeEdge.detect(at: NSPoint(x: 200, y: 4), in: panelBounds)
        let detectBL = GlassPanelResizeEdge.detect(at: NSPoint(x: 6, y: 6), in: panelBounds)
        let detectBR = GlassPanelResizeEdge.detect(at: NSPoint(x: 420, y: 8), in: panelBounds)

        let screenVis = NSRect(x: 0, y: 40, width: 1440, height: 820)
        let baseFrame = NSRect(x: 500, y: 200, width: 428, height: 590)
        let fRight = GlassPanelResizeEdge.resizedFrame(from: baseFrame, edge: .right, delta: NSPoint(x: 80, y: 0), visibleFrame: screenVis)
        let fLeft = GlassPanelResizeEdge.resizedFrame(from: baseFrame, edge: .left, delta: NSPoint(x: -70, y: 0), visibleFrame: screenVis)
        let fBottom = GlassPanelResizeEdge.resizedFrame(from: baseFrame, edge: .bottom, delta: NSPoint(x: 0, y: -90), visibleFrame: screenVis)
        let fMinClamp = GlassPanelResizeEdge.resizedFrame(from: baseFrame, edge: .bottomRight, delta: NSPoint(x: -300, y: 300), visibleFrame: screenVis)
        let compactVis = NSRect(x: 0, y: 0, width: 520, height: 600)
        let clampedCompact = GlassPanelStyle.clampedSize(NSSize(width: 900, height: 900), visibleFrame: compactVis)

        if detectCenter == .none
            && detectLeft == .left
            && detectRight == .right
            && detectBottom == .bottom
            && detectBL == .bottomLeft
            && detectBR == .bottomRight
            && fRight.width == 508 && fRight.minX == baseFrame.minX && fRight.maxY == baseFrame.maxY
            && fLeft.width == 498 && fLeft.maxX == baseFrame.maxX && fLeft.maxY == baseFrame.maxY
            && fBottom.height == 680 && fBottom.maxY == baseFrame.maxY
            && fMinClamp.width == 428 && fMinClamp.height == 590
            && clampedCompact.width == 504 && clampedCompact.height == 590 {
            print("PASS [glass-panel-resize]: edges=ok anchors=maxX/maxY clamp=\(Int(clampedCompact.width))x\(Int(clampedCompact.height))")
        } else {
            print("FAIL [glass-panel-resize]")
            ok = false
        }

        let overlayScript = """
        ObjC.import("AppKit");
        const app = $.NSApplication.sharedApplication;
        app.setActivationPolicy($.NSApplicationActivationPolicyAccessory);
        app.finishLaunching;
        const scr = $.NSScreen.mainScreen || ($.NSScreen.screens.count > 0 ? $.NSScreen.screens.objectAtIndex(0) : null);
        const scrFrame = scr ? scr.frame : $.NSMakeRect(0, 0, 1440, 900);
        const w = Math.max(scrFrame.size.width, 1440);
        const h = Math.max(scrFrame.size.height, 900);
        const frame = $.NSMakeRect(scrFrame.origin.x, scrFrame.origin.y, w, h);
        const win = $.NSWindow.alloc.initWithContentRectStyleMaskBackingDefer(frame, $.NSWindowStyleMaskBorderless, $.NSBackingStoreBuffered, false);
        win.setLevel(2147483629);
        win.setTitle($("BetterDisplay Compositor Filter Overlay for Display 1"));
        win.setBackgroundColor($.NSColor.blackColor.colorWithAlphaComponent(0.01));
        win.setOpaque(false);
        win.setIgnoresMouseEvents(true);
        win.orderFrontRegardless;
        $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(3.0));
        """
        let overlayProc = Process()
        overlayProc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        overlayProc.arguments = ["-l", "JavaScript", "-e", overlayScript]
        overlayProc.standardOutput = FileHandle.nullDevice
        overlayProc.standardError = FileHandle.nullDevice
        var overlayAppeared = false
        var overlayDetectedAsCapture = false
        do {
            try overlayProc.run()
            defer {
                if overlayProc.isRunning {
                    overlayProc.terminate()
                }
            }
            let childPid = overlayProc.processIdentifier
            let deadline = Date().addingTimeInterval(2.0)
            while Date() < deadline {
                if let wins = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
                   wins.contains(where: { (($0[kCGWindowOwnerPID as String] as? Int32) ?? 0) == childPid }) {
                    overlayAppeared = true
                    break
                }
                Thread.sleep(forTimeInterval: 0.025)
            }
            if overlayAppeared {
                if Thread.isMainThread {
                    overlayDetectedAsCapture = MainActor.assumeIsolated { GlassPanelPresenter.isScreenCaptureActive() }
                } else {
                    overlayDetectedAsCapture = DispatchQueue.main.sync {
                        MainActor.assumeIsolated { GlassPanelPresenter.isScreenCaptureActive() }
                    }
                }
            }
        } catch {
            overlayAppeared = false
        }
        if overlayAppeared && !overlayDetectedAsCapture {
            print("PASS [glass-panel-overlay-not-capture]: compositorOverlayIgnored=true")
        } else {
            print("FAIL [glass-panel-overlay-not-capture]: appeared=\(overlayAppeared) detectedAsCapture=\(overlayDetectedAsCapture)")
            ok = false
        }

        let selfPid = ProcessInfo.processInfo.processIdentifier
        let selfCfg = MonitoredAppConfig(
            id: "self-test-proc",
            name: "SelfTestProc",
            bundlePath: nil,
            processPatterns: [ProcessInfo.processInfo.processName],
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            iconSymbol: "sparkles"
        )
        let nativeProc = SystemCollectors.collectProcessMap(apps: [selfCfg])
        let nativeIfaces = SystemCollectors.collectInterfaceAddressesNative()
        let nativeConns = SystemCollectors.collectConnections(
            pidToAppId: [selfPid: "self-test-proc"],
            pidToName: [selfPid: ProcessInfo.processInfo.processName],
            proxyHost: "127.0.0.1",
            proxyPort: 1087,
            tunnelHealth: TunnelHealth()
        )
        if nativeProc.pidToAppId[selfPid] == "self-test-proc"
            && nativeProc.pidToName[selfPid] != nil
            && !nativeIfaces.ipv4s.isEmpty
            && nativeConns.count >= 0 {
            print("PASS [native-collectors]: selfPid=\(selfPid) ifaces=\(nativeIfaces.ipv4s.count)")
        } else {
            print("FAIL [native-collectors]: pidFound=\(nativeProc.pidToAppId[selfPid] ?? "nil") ifaces=\(nativeIfaces.ipv4s.count)")
            ok = false
        }

        if !runRouteAndGuardTests() {
            ok = false
        }
        if !runProcessAndPartialTunTests() {
            ok = false
        }

        return ok
    }

    static func runRouteAndGuardTests() -> Bool {
        let qFast = LatencyQuality.classify(ms: 120)
        let qMod = LatencyQuality.classify(ms: 400)
        let qSlow = LatencyQuality.classify(ms: 950)
        let flagJP = CountryFlag.emoji(for: "JP")
        let flagUS = CountryFlag.emoji(for: "us")
        let flagNil = CountryFlag.emoji(for: nil)
        let tp = TrafficPoint(bytesInPerSec: 100, bytesOutPerSec: 50, safeBytesPerSec: 150, leakBytesPerSec: 0)

        // WebRTC RFC 5389 STUN codec & classifier test
        let tx = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C])
        let stunReq = NetworkClassifier.buildSTUNBindingRequest(transactionId: tx)
        let reqOk = stunReq.count == 20 && stunReq[0] == 0x00 && stunReq[1] == 0x01
            && Array(stunReq[4..<8]) == NetworkClassifier.stunMagicCookie

        // Craft STUN Binding Success Response encoding 203.0.113.42 via XOR-MAPPED-ADDRESS (0x0020)
        // IP bytes: 203 (0xCB), 0 (0x00), 113 (0x71), 42 (0x2A) XOR cookie [0x21, 0x12, 0xA4, 0x42]
        let xorB0 = UInt8(203) ^ 0x21
        let xorB1 = UInt8(0) ^ 0x12
        let xorB2 = UInt8(113) ^ 0xA4
        let xorB3 = UInt8(42) ^ 0x42
        var stunResp = Data([
            0x01, 0x01, 0x00, 0x0C, // Success, attr len = 12
            0x21, 0x12, 0xA4, 0x42  // Magic cookie
        ])
        stunResp.append(tx)
        stunResp.append(contentsOf: [
            0x00, 0x20, 0x00, 0x08, // XOR-MAPPED-ADDRESS, len = 8
            0x00, 0x01, 0x1F, 0x90, // Reserved + IPv4 + XOR port
            xorB0, xorB1, xorB2, xorB3
        ])
        let decodedIP = NetworkClassifier.parseSTUNBindingResponse(stunResp, expectedTransactionId: tx)
        let webrtcConnOk = NetworkClassifier.isWebRTCLeakConnection(proto: "UDP", remotePort: 19302, routeKind: .directLeak)
            && !NetworkClassifier.isWebRTCLeakConnection(proto: "UDP", remotePort: 3478, routeKind: .shadowrocketTUN)
            && !NetworkClassifier.isWebRTCLeakConnection(proto: "UDP", remotePort: 53, routeKind: .directLeak)
            && !NetworkClassifier.isWebRTCLeakConnection(proto: "TCP", remotePort: 443, routeKind: .directLeak)
        let latencyOk = SystemCollectors.computeEffectiveLatencyMs(pretransferSec: 0.585, startTransferSec: 0.735, totalSec: 0.736) == 150
            && SystemCollectors.computeEffectiveLatencyMs(pretransferSec: nil, startTransferSec: nil, totalSec: 0.120) == 120

        let pass = qFast == .fast && qFast.label == "流畅"
            && qMod == .moderate && qMod.label == "一般"
            && qSlow == .slow && qSlow.label == "偏慢"
            && flagJP == "🇯🇵" && flagUS == "🇺🇸" && flagNil == "🌐"
            && tp.safeBytesPerSec == 150 && tp.leakBytesPerSec == 0
            && reqOk && decodedIP == "203.0.113.42" && webrtcConnOk && latencyOk
        print("\(pass ? "PASS" : "FAIL") [route-guard-webrtc]: latency+flags+stun=\(decodedIP ?? "nil")+webrtcClassifier ok")
        return pass
    }

    static func runProxyControllerTests() -> Bool {
        let sample = """
        {
          "proxies": {
            "GLOBAL": {"name":"GLOBAL","type":"Selector","now":"Proxies","all":["Proxies","DIRECT"]},
            "Proxies": {"name":"Proxies","type":"Selector","now":"HK","all":["HK","SG","JP"]},
            "Google": {"name":"Google","type":"Selector","now":"US","all":["Proxies","US","SG","JP"]},
            "Auto": {"name":"Auto","type":"URLTest","now":"SG","all":["SG","JP"]},
            "SG": {"name":"SG","type":"Shadowsocks","history":[{"delay":48}]},
            "JP": {"name":"JP","type":"Shadowsocks","history":[{"delay":72}]}
          }
        }
        """.data(using: .utf8)!
        let groups = ProxyControllerClient.parseProxiesJSON(sample)
        let googleGroup = groups.first(where: { $0.name == "Google" })
        let autoGroup = groups.first(where: { $0.name == "Auto" })
        let inferredGoogle = ProxyControllerClient.inferBestGroup(appName: "Google Chrome", customPolicyName: "", groups: groups)
        let inferredExplicit = ProxyControllerClient.inferBestGroup(appName: "Custom App", customPolicyName: "Proxies", groups: groups)

        let ok = groups.count == 4
            && groups.last?.name == "GLOBAL"
            && googleGroup?.canSwitch == true
            && googleGroup?.nodeDelays["SG"] == 48
            && googleGroup?.nodeDelays["JP"] == 72
            && autoGroup?.canSwitch == false
            && inferredGoogle == "Google"
            && inferredExplicit == "Proxies"
        print("\(ok ? "PASS" : "FAIL") [proxy-controller]: groups=\(groups.count) inferredGoogle=\(inferredGoogle ?? "nil")")
        return ok
    }

    static func runGuardProxyTests() -> Bool {
        // Spin up a minimal POSIX mock upstream HTTP CONNECT echo server on 127.0.0.1:0
        let mockFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard mockFD >= 0 else {
            print("FAIL [guard-proxy]: failed creating mock upstream socket")
            return false
        }
        var reuse: Int32 = 1
        _ = Darwin.setsockopt(mockFD, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        GuardProxyServer.enableNoSigPipe(mockFD)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let boundOK = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(mockFD, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        } == 0 && Darwin.listen(mockFD, 32) == 0
        guard boundOK else {
            _ = Darwin.close(mockFD)
            print("FAIL [guard-proxy]: failed binding mock upstream")
            return false
        }

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(mockFD, sockPtr, &addrLen)
            }
        }
        let upPort = Int(UInt16(bigEndian: boundAddr.sin_port))

        final class MockGateState: @unchecked Sendable {
            private let lock = NSLock()
            var upstreamConnects = 0
            var probeIP = "203.0.113.42"
            var probeCalls = 0
            var blockEvents = 0

            func incUpstream() { lock.lock(); upstreamConnects += 1; lock.unlock() }
            func incBlock() { lock.lock(); blockEvents += 1; lock.unlock() }
            func nextProbeIP() -> String {
                lock.lock()
                defer { lock.unlock() }
                probeCalls += 1
                return probeIP
            }
            func setProbeIP(_ ip: String) { lock.lock(); probeIP = ip; lock.unlock() }
            func snapshot() -> (connects: Int, probes: Int, blocks: Int) {
                lock.lock()
                defer { lock.unlock() }
                return (upstreamConnects, probeCalls, blockEvents)
            }
        }

        let state = MockGateState()
        let mockClosed = CloseableFD(mockFD)
        let q = DispatchQueue(label: "ai.netguard.selftest.mockupstream", attributes: .concurrent)
        q.async {
            while true {
                let lfd = mockClosed.rawFD
                if lfd < 0 { break }
                var cAddr = sockaddr_storage()
                var cLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let cfd = withUnsafeMutablePointer(to: &cAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sPtr in
                        Darwin.accept(lfd, sPtr, &cLen)
                    }
                }
                if cfd < 0 { break }
                let client = CloseableFD(cfd)
                Thread.detachNewThread {
                    defer { client.closeIfOpen() }
                    var hdrBuf = [UInt8](repeating: 0, count: 2048)
                    let n = hdrBuf.withUnsafeMutableBytes { p -> Int in
                        guard let base = p.baseAddress else { return -1 }
                        return Darwin.recv(client.rawFD, base, p.count, 0)
                    }
                    guard n > 0 else { return }
                    state.incUpstream()
                    let okResp = Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8)
                    _ = okResp.withUnsafeBytes { p in
                        Darwin.send(client.rawFD, p.baseAddress, okResp.count, 0)
                    }
                    var echoBuf = [UInt8](repeating: 0, count: 2048)
                    while true {
                        let rn = echoBuf.withUnsafeMutableBytes { p -> Int in
                            guard let base = p.baseAddress else { return -1 }
                            return Darwin.recv(client.rawFD, base, p.count, 0)
                        }
                        if rn <= 0 { break }
                        _ = Darwin.send(client.rawFD, &echoBuf, rn, 0)
                    }
                }
            }
        }
        defer { mockClosed.closeIfOpen() }

        let server = GuardProxyServer(
            probeHandler: { _, _ in
                let ipNow = state.nextProbeIP()
                return ExitProbeResult(
                    targetName: "Mock",
                    ip: ipNow,
                    country: "JP",
                    colo: "NRT",
                    latencyMs: 50,
                    error: nil,
                    checkedAt: Date(),
                    matchesExpected: true
                )
            },
            blockHandler: { _ in
                state.incBlock()
            }
        )

        guard let gatePort = try? server.start(port: 0) else {
            print("FAIL [guard-proxy]: failed starting GuardProxyServer on port 0")
            return false
        }
        defer { server.stop() }

        server.updateConfig(GuardProxyConfig(
            listenPort: gatePort,
            upstreamHost: "127.0.0.1",
            upstreamPort: upPort,
            upstreamOpen: true,
            expectedCountries: "JP",
            expectedIPPrefix: "",
            expectedExitIP: "203.0.113.42",
            baselineExitIP: "203.0.113.42",
            enforceIPDrift: true,
            killSwitchPausedUntil: nil,
            cacheTTLSeconds: 5.0
        ))

        func connectGate(target: String, extraHeader: String = "") -> (fd: CloseableFD, status: Int, headerText: String)? {
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return nil }
            let wrapper = CloseableFD(fd)
            var a = sockaddr_in()
            a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = in_port_t(UInt16(gatePort).bigEndian)
            a.sin_addr.s_addr = inet_addr("127.0.0.1")
            let res = withUnsafePointer(to: &a) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sPtr in
                    Darwin.connect(fd, sPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard res == 0 else { return nil }
            let req = "CONNECT \(target) HTTP/1.1\r\nHost: \(target)\r\n\(extraHeader)\r\n"
            let data = Data(req.utf8)
            _ = data.withUnsafeBytes { p in
                Darwin.send(fd, p.baseAddress, data.count, 0)
            }
            var rBuf = [UInt8](repeating: 0, count: 4096)
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard Darwin.poll(&pfd, 1, 2500) > 0 else { return nil }
            let rn = rBuf.withUnsafeMutableBytes { p -> Int in
                guard let base = p.baseAddress else { return -1 }
                return Darwin.recv(fd, base, p.count, 0)
            }
            guard rn > 0 else { return nil }
            let txt = String(decoding: rBuf[..<rn], as: UTF8.self)
            let code = Int(txt.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first ?? "0") ?? 0
            return (wrapper, code, txt)
        }

        // 1. Live drill (must return 503 with 0 upstream connects)
        let drill = server.runDrill()
        let connectsAfterDrill = state.snapshot().connects

        // 2. Allow protected domain + verify echo + cache hit
        var allowAndEchoOk = false
        var activeTunnelToTestKill: CloseableFD? = nil
        if let conn1 = connectGate(target: "api.anthropic.com:443"), conn1.status == 200 {
            let hello = Data("hello".utf8)
            _ = hello.withUnsafeBytes { p in Darwin.send(conn1.fd.rawFD, p.baseAddress, hello.count, 0) }
            var eBuf = [UInt8](repeating: 0, count: 16)
            var pfd = pollfd(fd: conn1.fd.rawFD, events: Int16(POLLIN), revents: 0)
            if Darwin.poll(&pfd, 1, 1500) > 0 {
                let en = eBuf.withUnsafeMutableBytes { p -> Int in Darwin.recv(conn1.fd.rawFD, p.baseAddress!, p.count, 0) }
                if en == 5 && String(decoding: eBuf[..<en], as: UTF8.self) == "hello" {
                    allowAndEchoOk = true
                }
            }
            activeTunnelToTestKill = conn1.fd
        }

        if let conn2 = connectGate(target: "claude.ai:443"), conn2.status == 200 {
            conn2.fd.closeIfOpen()
        } else {
            allowAndEchoOk = false
        }

        let snapBeforeDrift = state.snapshot()
        let probesBeforeDrift = snapBeforeDrift.probes
        let connectsBeforeDrift = snapBeforeDrift.connects

        // 3. Simulate IP drift + invalidate cache -> next CONNECT must fail 503 with 0 new upstream connects, and active tunnel must be severed
        state.setProbeIP("203.0.113.99")
        server.invalidateCache(reason: "node switch")

        var driftBlockedOk = false
        if let connBlocked = connectGate(target: "api.anthropic.com:443") {
            driftBlockedOk = connBlocked.status == 503 && connBlocked.headerText.lowercased().contains("x-ainetguard-blocked")
            connBlocked.fd.closeIfOpen()
        }

        let snapAfterDrift = state.snapshot()
        let connectsAfterDrift = snapAfterDrift.connects
        let firedBlocks = snapAfterDrift.blocks

        // Active protected tunnel should be severed cleanly
        var activeSeveredOk = false
        if let oldFD = activeTunnelToTestKill {
            var pfd = pollfd(fd: oldFD.rawFD, events: Int16(POLLIN), revents: 0)
            let pRes = Darwin.poll(&pfd, 1, 800)
            if pRes > 0 {
                var b = [UInt8](repeating: 0, count: 8)
                let rn = Darwin.recv(oldFD.rawFD, &b, b.count, 0)
                activeSeveredOk = (rn <= 0)
            }
            oldFD.closeIfOpen()
        }

        // 4. Non-protected host still passes
        var nonProtectedOk = false
        if let other = connectGate(target: "example.com:443") {
            nonProtectedOk = other.status == 200
            other.fd.closeIfOpen()
        }

        // 5. Pure-TUN audit test (no local proxy port open, full-tunnel TUN active)
        var tunSettings = ConfigStore.defaultSettings()
        tunSettings.expectedExitIP = "203.0.113.42"
        tunSettings.expectedExitCountry = "JP"
        var tunHealth = TunnelHealth()
        tunHealth.proxyPortOpen = false
        tunHealth.shadowrocketTunnelUp = true
        tunHealth.shadowrocketInterface = "utun7"
        tunHealth.detectedProxySource = "纯 TUN 隧道 · utun7"
        let tunProbe = ExitProbeResult(targetName: "Claude", ip: "203.0.113.42", country: "JP", colo: "NRT", latencyMs: 80, error: nil, checkedAt: Date(), matchesExpected: true)
        let tunAudit = HealthAuditEngine.runAudit(settings: tunSettings, tunnelHealth: tunHealth, snapshots: [], claudeProbe: tunProbe, webRTCProbe: nil)
        let pureTunAuditOk = (tunAudit.items.first(where: { $0.id == "proxy_port" })?.passed ?? false)
            && (tunAudit.items.first(where: { $0.id == "cli_bound" })?.passed ?? false)
            && (tunAudit.items.first(where: { $0.id == "vpn_tun" })?.passed ?? false)

        // Active CLI proxy without GUI bundle (e.g. crown-cli) should NOT suggest opening an unrelated client like Shadowrocket
        var crownHealth = TunnelHealth()
        crownHealth.proxyPortOpen = true
        crownHealth.detectedProxyPort = 1235
        crownHealth.detectedProxySource = "系统代理 · Crown"
        crownHealth.detectedProxyAppName = "Crown"
        crownHealth.detectedProxyAppPath = nil
        crownHealth.shadowrocketTunnelUp = false
        let crownAudit = HealthAuditEngine.runAudit(settings: tunSettings, tunnelHealth: crownHealth, snapshots: [], claudeProbe: tunProbe, webRTCProbe: nil)
        let crownTunItem = crownAudit.items.first(where: { $0.id == "vpn_tun" })
        let crownNoWrongApp = (crownTunItem?.passed == false)
            && (crownTunItem?.fixAction == .openSystemNetworkSettings)
            && !(crownTunItem?.fixTitle?.contains("Shadowrocket") ?? false)

        // 6. Strict 0-cache mode: silent IP rotation (without invalidating cache) is caught on the very next request, and probe error fails closed
        state.setProbeIP("203.0.113.42")
        server.updateConfig(GuardProxyConfig(
            listenPort: gatePort,
            upstreamHost: "127.0.0.1",
            upstreamPort: upPort,
            upstreamOpen: true,
            expectedCountries: "JP",
            expectedIPPrefix: "",
            expectedExitIP: "203.0.113.42",
            baselineExitIP: "203.0.113.42",
            enforceIPDrift: true,
            killSwitchPausedUntil: nil,
            cacheTTLSeconds: 0.0,
            strictNoCache: true
        ))
        var strictActiveFD: CloseableFD? = nil
        var strictAllowedFirst = false
        let strictProbesBefore = state.snapshot().probes
        if let sc1 = connectGate(target: "claude.ai:443"), sc1.status == 200 {
            strictAllowedFirst = true
            strictActiveFD = sc1.fd
        }
        // Silently rotate IP without calling invalidateCache()
        state.setProbeIP("203.0.113.77")
        let strictConnectsBeforeDrift = state.snapshot().connects
        var strictCaughtImmediate = false
        if let sc2 = connectGate(target: "api.anthropic.com:443") {
            strictCaughtImmediate = (sc2.status == 503) && state.snapshot().connects == strictConnectsBeforeDrift
            sc2.fd.closeIfOpen()
        }
        var strictSeveredActive = false
        if let oldStrict = strictActiveFD {
            var pfd = pollfd(fd: oldStrict.rawFD, events: Int16(POLLIN), revents: 0)
            if Darwin.poll(&pfd, 1, 800) > 0 {
                var b = [UInt8](repeating: 0, count: 8)
                strictSeveredActive = Darwin.recv(oldStrict.rawFD, &b, b.count, 0) <= 0
            }
            oldStrict.closeIfOpen()
        }
        // Probe returns empty IP -> fail closed (503)
        state.setProbeIP("")
        var strictFailClosedOnError = false
        if let sc3 = connectGate(target: "claude.ai:443") {
            strictFailClosedOnError = (sc3.status == 503)
            sc3.fd.closeIfOpen()
        }
        let strictProbesAfter = state.snapshot().probes
        let strictNoCacheOk = strictAllowedFirst
            && strictCaughtImmediate
            && strictSeveredActive
            && strictFailClosedOnError
            && (strictProbesAfter - strictProbesBefore) >= 3

        let st = server.status()

        // 7. SOCKS5 mixed-protocol allow + echo + IP-drift 0-byte block + loop detection
        func connectSocks5Gate(domain: String) -> (fd: CloseableFD, rep: UInt8)? {
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return nil }
            let wrapper = CloseableFD(fd)
            var a = sockaddr_in()
            a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = in_port_t(UInt16(gatePort).bigEndian)
            a.sin_addr.s_addr = inet_addr("127.0.0.1")
            let res = withUnsafePointer(to: &a) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sPtr in
                    Darwin.connect(fd, sPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard res == 0 else { return nil }
            let greet = Data([0x05, 0x01, 0x00])
            _ = greet.withUnsafeBytes { p in Darwin.send(fd, p.baseAddress, greet.count, 0) }
            var gBuf = [UInt8](repeating: 0, count: 2)
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard Darwin.poll(&pfd, 1, 2000) > 0,
                  Darwin.recv(fd, &gBuf, 2, 0) == 2,
                  gBuf[0] == 0x05, gBuf[1] == 0x00 else {
                return nil
            }
            let domBytes = Array(domain.utf8)
            var req = Data([0x05, 0x01, 0x00, 0x03, UInt8(domBytes.count)])
            req.append(contentsOf: domBytes)
            req.append(contentsOf: [0x01, 0xBB]) // port 443
            _ = req.withUnsafeBytes { p in Darwin.send(fd, p.baseAddress, req.count, 0) }
            var repBuf = [UInt8](repeating: 0, count: 10)
            guard Darwin.poll(&pfd, 1, 2500) > 0,
                  Darwin.recv(fd, &repBuf, 10, 0) == 10 else {
                return nil
            }
            return (wrapper, repBuf[1])
        }

        state.setProbeIP("203.0.113.42")
        server.invalidateCache(reason: "socks5-test")
        var socksAllowEchoOk = false
        if let sk1 = connectSocks5Gate(domain: "api.anthropic.com"), sk1.rep == 0x00 {
            let msg = Data("socks5-ok".utf8)
            _ = msg.withUnsafeBytes { p in Darwin.send(sk1.fd.rawFD, p.baseAddress, msg.count, 0) }
            var eBuf = [UInt8](repeating: 0, count: 32)
            var pfd = pollfd(fd: sk1.fd.rawFD, events: Int16(POLLIN), revents: 0)
            if Darwin.poll(&pfd, 1, 1500) > 0 {
                let en = Darwin.recv(sk1.fd.rawFD, &eBuf, eBuf.count, 0)
                if en == msg.count && String(decoding: eBuf[..<en], as: UTF8.self) == "socks5-ok" {
                    socksAllowEchoOk = true
                }
            }
            sk1.fd.closeIfOpen()
        }
        state.setProbeIP("203.0.113.88")
        let socksConnectsBefore = state.snapshot().connects
        var socksDriftBlockedOk = false
        if let sk2 = connectSocks5Gate(domain: "claude.ai") {
            socksDriftBlockedOk = (sk2.rep == 0x02) && (state.snapshot().connects == socksConnectsBefore)
            sk2.fd.closeIfOpen()
        }

        // Keep tunnels open while checking that later clients can still relay data.
        // The mock upstream must not consume the dispatch workers under test.
        func checkConcurrentRelay() -> Bool {
            state.setProbeIP("203.0.113.42")
            server.invalidateCache(reason: "concurrent relay test")
            var clients: [CloseableFD] = []
            defer { clients.forEach { $0.closeIfOpen() } }
            for _ in 0..<40 {
                guard let conn = connectGate(target: "claude.ai:443"), conn.status == 200 else { return false }
                clients.append(conn.fd)
                let fd = conn.fd.rawFD
                var byte: UInt8 = 0x41
                guard Darwin.send(fd, &byte, 1, 0) == 1 else { return false }
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                byte = 0
                guard Darwin.poll(&pfd, 1, 2500) > 0,
                      Darwin.recv(fd, &byte, 1, 0) == 1, byte == 0x41 else { return false }
            }
            let before = state.snapshot().connects
            state.setProbeIP("203.0.113.99")
            server.invalidateCache(reason: "drift under load")
            guard let blocked = connectGate(target: "claude.ai:443") else { return false }
            defer { blocked.fd.closeIfOpen() }
            guard blocked.status == 503, state.snapshot().connects == before else { return false }
            return clients.allSatisfy { client in
                var pfd = pollfd(fd: client.rawFD, events: Int16(POLLIN), revents: 0)
                var byte: UInt8 = 0
                return Darwin.poll(&pfd, 1, 1500) > 0 && Darwin.recv(client.rawFD, &byte, 1, 0) == 0
            }
        }
        let concurrentRelayOk = checkConcurrentRelay()

        server.updateConfig(GuardProxyConfig(
            listenPort: gatePort,
            upstreamHost: "127.0.0.1",
            upstreamPort: gatePort,
            upstreamOpen: true
        ))
        let loopFlagOk = server.status().proxyLoopDetected

        let ok = drill.passed
            && connectsAfterDrill == 0
            && allowAndEchoOk
            && probesBeforeDrift == 1
            && driftBlockedOk
            && connectsAfterDrift == connectsBeforeDrift
            && activeSeveredOk
            && nonProtectedOk
            && pureTunAuditOk
            && crownNoWrongApp
            && strictNoCacheOk
            && socksAllowEchoOk
            && socksDriftBlockedOk
            && concurrentRelayOk
            && loopFlagOk
            && firedBlocks >= 1
            && st.blockedCount >= 1
            && st.killedTunnelsCount >= 1
        print("\(ok ? "PASS" : "FAIL") [guard-proxy]: drill=\(drill.passed) echo+cache=\(allowAndEchoOk && probesBeforeDrift == 1) drift0Byte=\(driftBlockedOk && connectsAfterDrift == connectsBeforeDrift) severed=\(activeSeveredOk) bypass=\(nonProtectedOk) pureTunAudit=\(pureTunAuditOk) crownNoWrongApp=\(crownNoWrongApp) strictNoCache=\(strictNoCacheOk) socks5=\(socksAllowEchoOk && socksDriftBlockedOk) concurrentRelay=\(concurrentRelayOk) loopFlag=\(loopFlagOk)")
        return ok
    }

    static func runProcessAndPartialTunTests() -> Bool {
        let commOut = """
          100     1 /Applications/Codex.app/Contents/MacOS/Codex
          101   100 /Applications/Codex.app/Contents/Frameworks/Codex Helper (Renderer).app/Contents/MacOS/Codex Helper (Renderer)
          102     1 /Applications/Codex.app/Contents/Helpers/SkyComputerUseService.app/Contents/MacOS/SkyComputerUseService
          103   100 /opt/homebrew/bin/node
        """
        let argsOut = """
          100 /Applications/Codex.app/Contents/MacOS/Codex --proxy-server=http://127.0.0.1:7890
          101 /Applications/Codex.app/Contents/Frameworks/Codex Helper (Renderer).app/Contents/MacOS/Codex Helper (Renderer) --type=renderer
          102 /Applications/Codex.app/Contents/Helpers/SkyComputerUseService.app/Contents/MacOS/SkyComputerUseService
          103 /opt/homebrew/bin/node /usr/local/lib/node_modules/@openai/codex/bin/codex.js
        """
        let entries = SystemCollectors.parseProcessTable(commOut: commOut, argsOut: argsOut)
        let namesOk = entries[101]?.executableDisplayName == "Codex Helper (Renderer)"
            && entries[102]?.executableDisplayName == "SkyComputerUseService"
            && entries[103]?.executableDisplayName == "node"

        let codexCfg = ConfigStore.knownAICatalog.first(where: { $0.id == "codex" })
        let codexCatalogOk = (codexCfg != nil)
            && (codexCfg?.processPatterns.contains("SkyComputerUseService") ?? false)
            && MonitoredAppConfig.inferAppId(from: "Codex") == "codex"

        let explicitConn = ConnectionRecord(id: "c1", pid: 101, processName: "Codex Helper (Renderer)", proto: "TCP", localIP: "127.0.0.1", localPort: 50001, remoteIP: "127.0.0.1", remotePort: 7890, state: "ESTABLISHED", routeKind: .proxyLock)
        let nodeConn = ConnectionRecord(id: "c2", pid: 103, processName: "node", proto: "TCP", localIP: "127.0.0.1", localPort: 50002, remoteIP: "127.0.0.1", remotePort: 7890, state: "ESTABLISHED", routeKind: .proxyLock)
        let helperTunConn = ConnectionRecord(id: "c3", pid: 102, processName: "SkyComputerUseService", proto: "TCP", localIP: "198.18.0.1", localPort: 50003, remoteIP: "198.18.0.42", remotePort: 443, state: "ESTABLISHED", routeKind: .shadowrocketTUN)
        let leakConn = ConnectionRecord(id: "c4", pid: 102, processName: "SkyComputerUseService", proto: "TCP", localIP: "192.168.1.5", localPort: 50004, remoteIP: "1.2.3.4", remotePort: 443, state: "ESTABLISHED", routeKind: .directLeak)

        let mixedWarn = AppNetworkSnapshot.computeTunnelWarnings(requireExplicitProxy: true, proxyPortOpen: true, hasDirectLeak: false, connections: [explicitConn, nodeConn, helperTunConn])
        let pureTunWarn = AppNetworkSnapshot.computeTunnelWarnings(requireExplicitProxy: true, proxyPortOpen: true, hasDirectLeak: false, connections: [helperTunConn])
        let allExplicitWarn = AppNetworkSnapshot.computeTunnelWarnings(requireExplicitProxy: true, proxyPortOpen: true, hasDirectLeak: false, connections: [explicitConn, nodeConn])
        let leakWarn = AppNetworkSnapshot.computeTunnelWarnings(requireExplicitProxy: true, proxyPortOpen: true, hasDirectLeak: true, connections: [explicitConn, helperTunConn, leakConn])

        let warningsOk = (!mixedWarn.tunOnly && mixedWarn.partialTun)
            && (pureTunWarn.tunOnly && !pureTunWarn.partialTun)
            && (!allExplicitWarn.tunOnly && !allExplicitWarn.partialTun)
            && (!leakWarn.tunOnly && !leakWarn.partialTun)

        let snap = AppNetworkSnapshot(
            config: MonitoredAppConfig(id: "codex", name: "Codex", bundlePath: "/Applications/Codex.app", processPatterns: ["Codex", "SkyComputerUseService"], enabled: true, isPriority: false, requireExplicitProxy: true, iconSymbol: "terminal"),
            isRunning: true,
            pids: [100, 101, 102, 103],
            connections: [explicitConn, nodeConn, helperTunConn],
            localIPCConnections: [],
            totalBytesIn: 0,
            totalBytesOut: 0,
            speedInBps: 0,
            speedOutBps: 0,
            history: [],
            primaryRoute: .proxyLock,
            hasDirectLeak: false,
            hasTunnelOnlyWarning: mixedWarn.tunOnly,
            hasPartialTunnelWarning: mixedWarn.partialTun,
            isFrozen: false,
            appExitProbe: nil,
            geoViolationMessage: nil,
            exitIPDriftMessage: nil
        )
        let procsOk = snap.explicitProxyProcesses == ["Codex Helper (Renderer)", "node"]
            && snap.tunProcesses == ["SkyComputerUseService"]
            && snap.representativeConnections(limit: 2).contains(where: { $0.processName == "SkyComputerUseService" })
            && snap.representativeConnections(limit: 2).contains(where: { $0.routeKind == .proxyLock })

        let ok = namesOk && codexCatalogOk && warningsOk && procsOk
        print("\(ok ? "PASS" : "FAIL") [process-partial-tun]: names=\(namesOk) codex=\(codexCatalogOk) warnings=\(warningsOk) procs=\(procsOk)")
        return ok
    }

    static func runSessionScannerTests() -> Bool {
        var allPassed = true
        func expect(_ label: String, _ ok: Bool, _ detail: String = "") {
            print(ok ? "PASS [\(label)]\(detail.isEmpty ? "" : ": \(detail)")"
                     : "FAIL [\(label)]\(detail.isEmpty ? "" : ": \(detail)")")
            if !ok { allPassed = false }
        }

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ainetguard-session-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let nowDate = iso.date(from: "2026-12-10T12:00:00.000Z")!
        let todayStamp = iso.string(from: nowDate)
        // Two days back is "this week, not today" in every timezone.
        let earlierStamp = iso.string(from: nowDate.addingTimeInterval(-2 * 86_400))

        func claudeLine(stamp: String, input: Int, output: Int, cacheRead: Int, cacheWrite: Int) -> String {
            "{\"timestamp\":\"\(stamp)\",\"type\":\"assistant\",\"message\":{\"model\":\"claude-sonnet-4-5\",\"usage\":{\"input_tokens\":\(input),\"output_tokens\":\(output),\"cache_read_input_tokens\":\(cacheRead),\"cache_creation_input_tokens\":\(cacheWrite)}}}\n"
        }
        func codexLine(stamp: String, input: Int, output: Int, cached: Int) -> String {
            "{\"timestamp\":\"\(stamp)\",\"type\":\"token_count\",\"payload\":{\"info\":{\"last_token_usage\":{\"input_tokens\":\(input),\"output_tokens\":\(output),\"cached_input_tokens\":\(cached)}}}}\n"
        }
        func append(_ text: String, to url: URL) {
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(text.utf8))
            try? handle.close()
        }
        func makeRoot(_ name: String) -> (URL, URL) {
            let r = root.appendingPathComponent(name, isDirectory: true)
            let p = r.appendingPathComponent("projects/p1", isDirectory: true)
            try? fm.createDirectory(at: p, withIntermediateDirectories: true)
            return (r, p)
        }

        // 1) Cold scan, unchanged scan, append-only scan, parity with full read.
        let (root1, proj1) = makeRoot("r1")
        let fileA = proj1.appendingPathComponent("a.jsonl")
        let c1 = claudeLine(stamp: todayStamp, input: 10, output: 5, cacheRead: 2, cacheWrite: 1)
        let x1 = codexLine(stamp: earlierStamp, input: 7, output: 3, cached: 1)
        try? (c1 + x1).write(to: fileA, atomically: true, encoding: .utf8)

        AISessionLogScanner.resetCacheForTests()
        let cold = AISessionLogScanner.scan(roots: [root1], now: nowDate, forceFull: true, useCache: false, persist: false)
        let coldDebug = AISessionLogScanner.lastScanDebug
        expect("session-cold",
               cold.todayTurns == 1 && cold.weekTurns == 2
                && cold.todayTotalTokens == 18 && cold.weekTotalTokens == 29
                && cold.todaySessions == 1 && cold.weekSessions == 1
                && cold.lastActiveModel == "claude-sonnet-4-5",
               "\(cold)")
        expect("session-cold-parsed", coldDebug.files == 1 && coldDebug.parsedLines == 2, "\(coldDebug)")

        let warm = AISessionLogScanner.scan(roots: [root1], now: nowDate, forceFull: false, useCache: true, persist: false)
        let warmDebug = AISessionLogScanner.lastScanDebug
        expect("session-unchanged-zero-io",
               warm == cold && warmDebug.skipped == 1 && warmDebug.bytesRead == 0 && warmDebug.parsedLines == 0,
               "\(warmDebug)")

        let c2 = claudeLine(stamp: todayStamp, input: 1, output: 1, cacheRead: 0, cacheWrite: 0)
        append(c2, to: fileA)
        let incremental = AISessionLogScanner.scan(roots: [root1], now: nowDate, forceFull: false, useCache: true, persist: false)
        let incrementalDebug = AISessionLogScanner.lastScanDebug
        expect("session-append-delta",
               incremental.todayTurns == 2 && incremental.weekTurns == 3
                && incremental.todayTotalTokens == 20
                && incrementalDebug.bytesRead == Int64(c2.utf8.count)
                && incrementalDebug.parsedLines == 1,
               "\(incrementalDebug)")

        AISessionLogScanner.resetCacheForTests()
        let full = AISessionLogScanner.scan(roots: [root1], now: nowDate, forceFull: true, useCache: false, persist: false)
        expect("session-append-parity", full == incremental, "full=\(full.todayTurns)/\(full.weekTurns) inc=\(incremental.todayTurns)/\(incremental.weekTurns)")

        // 2) A line split across two scans must be counted once, at completion.
        let (root2, proj2) = makeRoot("r2")
        let fileB = proj2.appendingPathComponent("b.jsonl")
        let c3 = claudeLine(stamp: todayStamp, input: 4, output: 2, cacheRead: 0, cacheWrite: 0)
        let splitAt = c3.index(c3.startIndex, offsetBy: c3.count / 2)
        try? String(c3[..<splitAt]).write(to: fileB, atomically: true, encoding: .utf8)

        AISessionLogScanner.resetCacheForTests()
        let partial = AISessionLogScanner.scan(roots: [root2], now: nowDate, forceFull: false, useCache: true, persist: false)
        expect("session-partial-not-counted", partial.todayTurns == 0 && partial.weekTurns == 0, "\(partial)")

        append(String(c3[splitAt...]), to: fileB)
        let completed = AISessionLogScanner.scan(roots: [root2], now: nowDate, forceFull: false, useCache: true, persist: false)
        expect("session-partial-counted-once", completed.todayTurns == 1 && completed.todayTotalTokens == 6, "\(completed)")

        // 3) A truncated/rewritten file falls back to a full parse.
        let (root3, proj3) = makeRoot("r3")
        let fileC = proj3.appendingPathComponent("c.jsonl")
        try? (c1 + x1).write(to: fileC, atomically: true, encoding: .utf8)
        AISessionLogScanner.resetCacheForTests()
        _ = AISessionLogScanner.scan(roots: [root3], now: nowDate, forceFull: true, useCache: false, persist: false)
        let rewritten = claudeLine(stamp: todayStamp, input: 4, output: 0, cacheRead: 0, cacheWrite: 0)
        try? rewritten.write(to: fileC, atomically: true, encoding: .utf8)
        let afterRewrite = AISessionLogScanner.scan(roots: [root3], now: nowDate, forceFull: false, useCache: true, persist: false)
        expect("session-rewrite-full-reparse",
               afterRewrite.todayTurns == 1 && afterRewrite.weekTurns == 1 && afterRewrite.todayTotalTokens == 4,
               "\(afterRewrite)")

        let systemUserApp = MonitoredAppConfig(
            id: "self-test-user-daemon",
            name: "UserDaemon",
            bundlePath: nil,
            processPatterns: ["cfprefsd", "UserEventAgent", "loginwindow", "Dock", "Finder"],
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            protectWithKillSwitch: false,
            iconSymbol: "terminal",
            probeURL: ""
        )
        let (userDaemonMap, _) = SystemCollectors.collectProcessMap(apps: [systemUserApp])
        expect("process-map-finds-early-user-daemon",
               !userDaemonMap.isEmpty,
               "found=\(userDaemonMap.keys.sorted())")

        return allPassed
    }

    static func runSessionScanBenchmark(roots: [String]) -> Bool {
        let urls = roots.isEmpty
            ? AISessionLogScanner.defaultRoots()
            : roots.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        AISessionLogScanner.resetCacheForTests()

        func measure(_ label: String, forceFull: Bool, useCache: Bool) -> (AISessionSummary, SessionScanDebug, Int) {
            let started = Date()
            let summary = AISessionLogScanner.scan(
                roots: urls, now: Date(), forceFull: forceFull, useCache: useCache, persist: false
            )
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            let debug = AISessionLogScanner.lastScanDebug
            print(String(format: "%-10s %6d ms  files=%d skipped=%d read=%d bytes=%lld parsed=%d budget=%d",
                         (label as NSString).utf8String!, ms, debug.files, debug.skipped,
                         debug.readFiles, debug.bytesRead, debug.parsedLines, debug.budgetHit ? 1 : 0))
            return (summary, debug, ms)
        }

        let (cold, _, coldMs) = measure("cold", forceFull: true, useCache: false)
        let (warm, warmDebug, warmMs) = measure("warm", forceFull: false, useCache: true)
        let (idle, idleDebug, idleMs) = measure("unchanged", forceFull: false, useCache: true)
        let ok = cold == warm && warm == idle
            && warmDebug.bytesRead == 0 && idleDebug.bytesRead == 0
        print("\(ok ? "PASS" : "FAIL") [session-benchmark] cold=\(coldMs)ms warm=\(warmMs)ms unchanged=\(idleMs)ms")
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

    static func runLocalizationTests() -> Bool {
        var passed = 0
        var failed = 0
        func check(_ cond: Bool, _ name: String) {
            if cond { passed += 1 } else { failed += 1; print("FAIL [l10n] \(name)") }
        }
        check(L10n.isEnglish(preferredLanguages: ["en-US", "zh-Hans-CN"]), "英文首选语言识别为英文")
        check(L10n.isEnglish(preferredLanguages: ["en"]), "en 识别为英文")
        check(!L10n.isEnglish(preferredLanguages: ["zh-Hans-CN", "en-US"]), "中文首选语言不切英文")
        check(!L10n.isEnglish(preferredLanguages: []), "空语言列表默认中文")
        check(L10n.effectiveLanguage(override: "en", preferredLanguages: ["zh-Hans-CN"]) == "en", "手动切换英文优先于系统语言")
        check(L10n.effectiveLanguage(override: "zh-Hans", preferredLanguages: ["en-US"]) == "zh-Hans", "手动切换中文优先于系统语言")
        check(L10n.effectiveLanguage(override: "", preferredLanguages: ["en-US"]) == "en", "跟随系统英文")
        check(L10n.effectiveLanguage(override: "", preferredLanguages: ["zh-Hans-CN"]) == "zh-Hans", "跟随系统中文")
        check(L10n.translate("安全闸门") == "Security Gate", "精确匹配")
        check(L10n.translate("界面语言") == "Interface language", "语言设置文案翻译")
        check(L10n.translate("应用监控 (3)") == "App Monitoring (3)", "模板占位符回填")
        check(L10n.translate("不存在的字符串 XYZ") == "不存在的字符串 XYZ", "未知字符串原样返回")
        let cjk = try! NSRegularExpression(pattern: "[\\u4e00-\\u9fff]")
        let ph = try! NSRegularExpression(pattern: "\\{[0-9]+\\}")
        var tableOK = true
        for (zh, en) in L10n.enTable {
            if en.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { tableOK = false; break }
            let enRange = NSRange(location: 0, length: (en as NSString).length)
            if cjk.firstMatch(in: en, range: enRange) != nil { tableOK = false; break }
            let zhPh = Set(matches(ph, zh))
            let enPh = Set(matches(ph, en))
            if zhPh != enPh { tableOK = false; break }
        }
        check(tableOK, "英文翻译表非空、无中文、占位符一致")
        check(L10n.enTable.count > 500, "翻译表覆盖主要界面文案")
        if let stringsPath = Bundle.main.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: "en"),
           let dict = NSDictionary(contentsOfFile: stringsPath) as? [String: String] {
            check(dict["安全闸门"] == "Security Gate", "英文 Localizable.strings 可读取")
            check(dict["应用监控 (%lld)"] == "App Monitoring (%lld)", "英文格式化文案存在")
            check(dict["界面语言"] == "Interface language", "语言切换文案存在")
        } else if Bundle.main.bundleURL.pathExtension == "app" {
            check(false, "应用包内应包含 en.lproj/Localizable.strings")
        }
        print("Localization tests: \(passed) passed, \(failed) failed")
        return failed == 0
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> [String] {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        return regex.matches(in: text, range: range).map { ns.substring(with: $0.range) }
    }
}
