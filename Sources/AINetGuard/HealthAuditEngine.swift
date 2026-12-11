import Darwin
import Foundation

enum HealthAuditEngine {
    static func runAudit(
        settings: AppSettings,
        tunnelHealth: TunnelHealth,
        snapshots: [AppNetworkSnapshot],
        claudeProbe: ExitProbeResult?,
        webRTCProbe: WebRTCProbeResult? = nil,
        dnsLeakProbe: DNSLeakProbeResult? = nil,
        exitIPQuality: ExitIPQuality? = nil,
        localTimeZone: TimeZone = .current
    ) -> HealthAuditReport {
        var items: [HealthCheckItem] = []
        let usesClaude = settings.hasClaudeEnabled

        // 1. Local proxy port or pure-TUN channel online (+15 or +20 without Claude CLI)
        let proxyMax = usesClaude ? 15 : 20
        let isPureTun = !tunnelHealth.proxyPortOpen && tunnelHealth.shadowrocketTunnelUp
        let proxyPass = tunnelHealth.proxyPortOpen || tunnelHealth.shadowrocketTunnelUp
        let proxyTitle = isPureTun ? "代理通道已在线" : "本地代理端口"
        let proxyDetail: String
        if tunnelHealth.proxyPortOpen {
            proxyDetail = "\(tunnelHealth.detectedProxySource) (\(tunnelHealth.detectedProxyHost):\(tunnelHealth.detectedProxyPort)) 已就绪"
        } else if isPureTun {
            let iface = tunnelHealth.shadowrocketInterface ?? "utun"
            proxyDetail = "纯虚拟网卡接管中（\(iface)）"
        } else {
            proxyDetail = "未检测到代理端口 \(tunnelHealth.detectedProxyPort)"
        }
        items.append(HealthCheckItem(
            id: "proxy_port",
            title: proxyTitle,
            detail: proxyDetail,
            guidance: proxyPass ? nil : "① 启动代理客户端（如 Shadowrocket / Clash / Surflare） ② 确认系统代理或虚拟网卡已开启。",
            points: proxyPass ? proxyMax : 0,
            maxPoints: proxyMax,
            passed: proxyPass,
            fixTitle: proxyPass ? nil : "前往代理设置",
            fixAction: proxyPass ? nil : .openProxySettings,
            secondaryTitle: proxyPass ? nil : "系统代理",
            secondaryAction: proxyPass ? nil : .openSystemProxySettings
        ))

        // 2. VPN / TUN tunnel active (+15)
        let tunPass = tunnelHealth.shadowrocketTunnelUp
        let detectedProxyApp = RuleGenerator.preferredProxyApp(for: tunnelHealth)
        items.append(HealthCheckItem(
            id: "vpn_tun",
            title: "全局防漏隧道 (TUN)",
            detail: tunPass
                ? "虚拟网卡 \(tunnelHealth.shadowrocketInterface ?? "utun") 已接管"
                : "未开 TUN 模式，部分终端或后台进程可能直连",
            guidance: tunPass ? nil : "① 在代理客户端开启「TUN / 增强模式」 ② 切回此页自动复检。",
            points: tunPass ? 15 : 0,
            maxPoints: 15,
            passed: tunPass,
            fixTitle: tunPass ? nil : (detectedProxyApp.map { "打开 \($0.name)" } ?? "系统网络"),
            fixAction: tunPass ? nil : (detectedProxyApp != nil ? .launchDetectedProxyApp : .openSystemNetworkSettings),
            secondaryTitle: (!tunPass && detectedProxyApp != nil) ? "系统网络" : nil,
            secondaryAction: (!tunPass && detectedProxyApp != nil) ? .openSystemNetworkSettings : nil
        ))

        // 3. Zero direct leaks (+20 or +25 without Claude CLI)
        let leakMax = usesClaude ? 20 : 25
        let leakApps = snapshots.filter { $0.hasDirectLeak }
        let noLeaks = leakApps.isEmpty
        items.append(HealthCheckItem(
            id: "no_leaks",
            title: "零公网直连泄漏",
            detail: noLeaks
                ? "所有被监控 AI 应用均未直连"
                : "发现直连：\(leakApps.map { $0.config.name }.joined(separator: "、"))",
            guidance: noLeaks ? nil : "① 开启断网保护防偷跑 ② 导出分流规则导入代理客户端。",
            points: noLeaks ? leakMax : 0,
            maxPoints: leakMax,
            passed: noLeaks,
            fixTitle: noLeaks ? nil : (!settings.killSwitchEnabled ? "开启断网保护" : "查看泄漏"),
            fixAction: noLeaks ? nil : (!settings.killSwitchEnabled ? .enableKillSwitch : .jumpToLeakSessions),
            secondaryTitle: noLeaks ? nil : (!settings.killSwitchEnabled ? "查看泄漏" : "生成防漏规则"),
            secondaryAction: noLeaks ? nil : (!settings.killSwitchEnabled ? .jumpToLeakSessions : .jumpToRules)
        ))

        // 4. WebRTC / STUN UDP anti-leak (+10)
        let activeWebRTCLeakApps = snapshots.filter { $0.hasWebRTCLeak }.map { $0.config.name }
        let webRTCLeaked = !activeWebRTCLeakApps.isEmpty || (webRTCProbe?.status == .leaked)
        let webRTCPass = !webRTCLeaked
        let webRTCDetail: String = {
            if !activeWebRTCLeakApps.isEmpty {
                return "发现 WebRTC/UDP 直连：\(activeWebRTCLeakApps.joined(separator: "、"))"
            }
            if let wp = webRTCProbe {
                return wp.detail
            }
            return "未检测到 WebRTC/UDP 泄漏"
        }()
        items.append(HealthCheckItem(
            id: "webrtc_leak",
            title: "WebRTC / UDP 防泄漏",
            detail: webRTCDetail,
            guidance: webRTCPass ? nil : "① 在代理客户端开启 TUN + UDP 转发或禁用 QUIC ② 浏览器关闭非代理 UDP。",
            points: webRTCPass ? 10 : 0,
            maxPoints: 10,
            passed: webRTCPass,
            fixTitle: webRTCPass ? nil : (!activeWebRTCLeakApps.isEmpty ? "查看泄漏" : "重新测速"),
            fixAction: webRTCPass ? nil : (!activeWebRTCLeakApps.isEmpty ? .jumpToLeakSessions : .probeExitNow),
            secondaryTitle: webRTCPass ? nil : "生成防漏规则",
            secondaryAction: webRTCPass ? nil : .jumpToRules
        ))

        // 5. Exit IP baseline / geo-fence compliance (+15 or +20 without Claude CLI)
        let exitMax = usesClaude ? 15 : 20
        let exitUnlockedPts = usesClaude ? 10 : 14
        let hasBaseline = !settings.expectedExitIP.isEmpty || !settings.expectedExitCountry.isEmpty
        let geoViolations = snapshots.compactMap { $0.geoViolationMessage }
        let exitPoints: Int
        let exitPass: Bool
        let exitDetail: String
        let exitGuidance: String?
        let exitFixTitle: String?
        let exitFixAction: HealthFixAction?
        let exitSecondaryTitle: String?
        let exitSecondaryAction: HealthFixAction?

        if !geoViolations.isEmpty {
            exitPoints = 0
            exitPass = false
            exitDetail = geoViolations.first ?? "出口地区不符合设置"
            exitGuidance = "① 在代理软件切回目标地区节点 ② 或在设置调整地区限制。"
            exitFixTitle = "调整围栏"
            exitFixAction = .openAppsSettings
            exitSecondaryTitle = "重新测速"
            exitSecondaryAction = .probeExitNow
        } else if hasBaseline {
            let matchOk = claudeProbe?.matchesExpected ?? false
            exitPoints = matchOk ? exitMax : 0
            exitPass = matchOk
            exitDetail = matchOk
                ? "出口稳定锁定 \(claudeProbe?.ip ?? settings.expectedExitIP) (\(claudeProbe?.country ?? settings.expectedExitCountry))"
                : "出口已变更为 \(claudeProbe?.ip ?? "-") (\(claudeProbe?.country ?? "-"))"
            exitGuidance = matchOk ? nil : "① 若属意外切节点请切回原节点 ② 若确认换新节点请点「更新基准」。"
            exitFixTitle = matchOk ? nil : (claudeProbe?.ip != nil ? "更新基准" : "出口设置")
            exitFixAction = matchOk ? nil : (claudeProbe?.ip != nil ? .lockExitIP : .openProxySettings)
            exitSecondaryTitle = matchOk ? nil : (claudeProbe?.ip != nil ? "出口设置" : "重新测速")
            exitSecondaryAction = matchOk ? nil : (claudeProbe?.ip != nil ? .openProxySettings : .probeExitNow)
        } else {
            exitPoints = exitUnlockedPts
            exitPass = true
            exitDetail = "未锁定出口基准（用稳定节点时建议锁定防漂移）"
            exitGuidance = "锁定当前出口 IP 后，节点意外切换将第一时间提醒。"
            exitFixTitle = claudeProbe?.ip != nil ? "锁定当前 IP" : "立即测速"
            exitFixAction = claudeProbe?.ip != nil ? .lockExitIP : .probeExitNow
            exitSecondaryTitle = "手动设置"
            exitSecondaryAction = .openProxySettings
        }
        items.append(HealthCheckItem(
            id: "exit_baseline",
            title: "稳定出口锁定",
            detail: exitDetail,
            guidance: exitGuidance,
            points: exitPoints,
            maxPoints: exitMax,
            passed: exitPass,
            fixTitle: exitFixTitle,
            fixAction: exitFixAction,
            secondaryTitle: exitSecondaryTitle,
            secondaryAction: exitSecondaryAction
        ))

        // 6. Claude Code CLI bound to local proxy (+15, only when Claude is enabled)
        if usesClaude {
            let cliBound = tunnelHealth.claudeSettingsBound
            let cliPass = cliBound || isPureTun
            let cliDetail: String
            if !cliPass {
                cliDetail = "Claude 终端未绑定代理，VPN 断开时可能直连"
            } else if tunnelHealth.claudeBoundToGuardProxy {
                let gPort = settings.guardProxyPort > 0 ? settings.guardProxyPort : 18999
                cliDetail = "Claude 终端已接入安全闸门 (:\(gPort))"
            } else if !cliBound && isPureTun {
                cliDetail = "纯 TUN 模式下由虚拟网卡接管"
            } else {
                cliDetail = "Claude 终端已绑定 127.0.0.1:\(tunnelHealth.detectedProxyPort)"
            }
            items.append(HealthCheckItem(
                id: "cli_bound",
                title: "Claude 终端防直连",
                detail: cliDetail,
                guidance: cliPass ? nil : "一键写入 ~/.claude/settings.json（自动跳过内网），断网时绝不裸连。",
                points: cliPass ? 15 : 0,
                maxPoints: 15,
                passed: cliPass,
                fixTitle: cliPass ? nil : "一键绑定",
                fixAction: cliPass ? nil : .bindClaudeCLI,
                secondaryTitle: cliPass ? nil : "断网设置",
                secondaryAction: cliPass ? nil : .openKillSwitchSettings
            ))
        }

        // 7. macOS Application Firewall (+10)
        let fwOut = SystemCollectors.runTool(
            "/usr/libexec/ApplicationFirewall/socketfilterfw",
            args: ["--getglobalstate"],
            timeout: 2.0
        )
        let fwEnabled = fwOut.contains("State = 1") || fwOut.contains("State = 2") || fwOut.lowercased().contains("enabled")
        items.append(HealthCheckItem(
            id: "macos_firewall",
            title: "macOS 系统防火墙",
            detail: fwEnabled
                ? "系统防火墙已开启"
                : "防火墙未开启，局域网设备可能探测本地端口",
            guidance: fwEnabled ? nil : "在「系统设置 → 网络 → 防火墙」中打开开关。",
            points: fwEnabled ? 10 : 0,
            maxPoints: 10,
            passed: fwEnabled,
            fixTitle: fwEnabled ? nil : "打开防火墙设置",
            fixAction: fwEnabled ? nil : .openFirewallSettings,
            secondaryTitle: nil,
            secondaryAction: nil
        ))

        // 7. Advisory: DNS leak detection (0 pts, non-blocking)
        let dnsLeaked = (dnsLeakProbe?.status == .leaked)
        let isShadowrocketActive = (detectedProxyApp?.name == "Shadowrocket")
            || tunnelHealth.detectedProxySource.lowercased().contains("shadowrocket")
        let dnsGuidance: String? = !dnsLeaked ? nil : (
            isShadowrocketActive
                ? "日常开发/需用内网与国内网站（推荐）：保留 system DNS 以免内网、Wi-Fi 认证页失效和国内 CDN 变慢；确保 AI 域名命中 DOMAIN-SUFFIX 代理且 IP-CIDR 带 no-resolve，并关闭浏览器「安全 DNS（DoH）」。\n检查 Shadowrocket [General] 中 dns-direct-system，若为 true 则所有直连域名会绕过 direct-dns-server 直接用系统 DNS，公司网络下会明文发给内网 DNS；建议改为 false，并把 direct-dns-server 设为国内 DoH（https://223.5.5.5/dns-query, https://doh.pub/dns-query）。内网域名用 [Host] 的 server:system 单独保留。\n严格防风控：直连域名用国内 DoH（阿里/腾讯），所有 IP-CIDR/GEOIP/IP-ASN 规则加 no-resolve，让国外域名只在代理远端解析；不要在大陆网络/企业网里把 DNS 改成海外 DoH（8.8.8.8/1.1.1.1 常被封锁，会导致 DNS 直接不可用）。"
                : "日常开发/需用内网与国内网站（推荐）：无需全局删除系统 DNS，以免内网、Wi-Fi 认证页失效和国内网站变慢；确保 AI 域名走代理规则、IP-CIDR 带 no-resolve，并关闭浏览器「安全 DNS（DoH）」。\n严格防风控/全局代理：在代理客户端开启 Fake-IP 或改用海外加密 DNS（DoH），并为公司内网/局域网域名保留本地 DNS 分流（nameserver-policy / [Host]）；注意不要在大陆网络/企业网里把 DNS 改成海外 DoH（8.8.8.8/1.1.1.1 常被封锁，会导致 DNS 直接不可用）。"
        )
        let dnsFixTitle: String? = !dnsLeaked ? nil : (isShadowrocketActive ? "为配置补 no-resolve" : "生成防漏规则")
        let dnsFixAction: HealthFixAction? = !dnsLeaked ? nil : (isShadowrocketActive ? .patchNoResolve : .jumpToRules)
        let dnsSecTitle: String? = !dnsLeaked ? nil : (detectedProxyApp.map { "打开 \($0.name)" } ?? "重新测速")
        let dnsSecAction: HealthFixAction? = !dnsLeaked ? nil : (detectedProxyApp != nil ? .launchDetectedProxyApp : .probeExitNow)
        items.append(HealthCheckItem(
            id: "dns_leak",
            title: "DNS 防泄露",
            detail: {
                let base = dnsLeakProbe?.detail ?? "等待测速或点击「重新体检」检测 DNS 解析出口"
                guard dnsLeaked else { return base }
                return base + "\n注：本检测使用随机域名，「生成防漏规则」只保护 AI 域名，随机域名仍会撞上你配置里原有的 IP 规则；需先给整份配置补 no-resolve 本项才会变绿。"
            }(),
            guidance: dnsGuidance,
            points: 0,
            maxPoints: 0,
            passed: !dnsLeaked,
            fixTitle: dnsFixTitle,
            fixAction: dnsFixAction,
            secondaryTitle: dnsSecTitle,
            secondaryAction: dnsSecAction,
            isAdvisory: true
        ))

        // 8. Advisory: System timezone consistency with exit region (0 pts, non-blocking)
        let tzCheck = SystemCollectors.evaluateTimezoneMatch(
            localTimeZone: localTimeZone,
            exitQuality: exitIPQuality,
            exitCountry: claudeProbe?.country ?? exitIPQuality?.country
        )
        items.append(HealthCheckItem(
            id: "timezone_match",
            title: "时区一致性",
            detail: tzCheck.detail,
            guidance: tzCheck.guidance,
            points: 0,
            maxPoints: 0,
            passed: tzCheck.matched,
            fixTitle: tzCheck.matched ? nil : "日期与时间",
            fixAction: tzCheck.matched ? nil : .openSystemDateTimeSettings,
            secondaryTitle: tzCheck.matched ? nil : "重新测速",
            secondaryAction: tzCheck.matched ? nil : .probeExitNow,
            isAdvisory: true
        ))

        let total = min(100, max(0, items.reduce(0) { $0 + $1.points }))
        return HealthAuditReport(score: total, items: items, auditedAt: Date())
    }

    static func runKillSwitchDryRun(settings: AppSettings, tunnelHealth: TunnelHealth) -> DryRunReport {
        var steps: [DryRunStepResult] = []

        // Step 1: Classifier direct-leak detection check
        let classified = NetworkClassifier.classify(
            localIP: "192.0.2.10",
            remoteIP: "160.79.104.10",
            remotePort: 443,
            proxyHost: tunnelHealth.detectedProxyHost,
            proxyPort: tunnelHealth.detectedProxyPort,
            tunnelHealth: tunnelHealth
        )
        let step1Pass = (classified == .directLeak)
        steps.append(DryRunStepResult(
            id: "dry_classify",
            title: "1. 模拟公网直连包检测",
            detail: step1Pass
                ? "成功识别 192.0.2.10 → 160.79.104.10:443 为直连泄漏 (directLeak)"
                : "分类结果异常: \(classified?.rawValue ?? "nil")",
            passed: step1Pass
        ))

        // Step 2: Spawn harmless /bin/sleep 20 dummy process and test SIGSTOP/SIGCONT or SIGTERM
        let dummy = Process()
        dummy.executableURL = URL(fileURLWithPath: "/bin/sleep")
        dummy.arguments = ["20"]
        dummy.standardInput = FileHandle.nullDevice
        dummy.standardOutput = FileHandle.nullDevice
        dummy.standardError = FileHandle.nullDevice

        var spawned = false
        do {
            try dummy.run()
            spawned = true
        } catch {
            steps.append(DryRunStepResult(
                id: "dry_spawn",
                title: "2. 断网动作信号演练",
                detail: "无法拉起测试进程 /bin/sleep: \(error.localizedDescription)",
                passed: false
            ))
        }

        if spawned {
            let pid = dummy.processIdentifier
            defer {
                _ = Darwin.kill(pid, SIGCONT)
                _ = Darwin.kill(pid, SIGKILL)
                dummy.waitUntilExit()
            }

            usleep(60_000)

            switch settings.killSwitchAction {
            case .freezeSIGSTOP, .alertOnly:
                let stopped = SystemCollectors.freezeProcesses([pid])
                usleep(80_000)
                let stateStopped = SystemCollectors.runTool("/bin/ps", args: ["-o", "state=", "-p", "\(pid)"], timeout: 2.0)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let isFrozen = !stopped.isEmpty && stateStopped.hasPrefix("T")

                let resumed = SystemCollectors.resumeProcesses([pid])
                usleep(80_000)
                let stateResumed = SystemCollectors.runTool("/bin/ps", args: ["-o", "state=", "-p", "\(pid)"], timeout: 2.0)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let isResumed = !resumed.isEmpty && !stateResumed.isEmpty && !stateResumed.hasPrefix("T")

                let pass = isFrozen && isResumed
                steps.append(DryRunStepResult(
                    id: "dry_signal",
                    title: "2. 沙盒进程冻结 (SIGSTOP) & 解冻 (SIGCONT) 演练",
                    detail: pass
                        ? "测试进程 PID \(pid) 已验证成功挂起 (state=\(stateStopped)) 并平滑恢复 (state=\(stateResumed))"
                        : "信号校验异常: stopState='\(stateStopped)', resumeState='\(stateResumed)'",
                    passed: pass
                ))

            case .terminateSIGTERM:
                let termed = SystemCollectors.terminateProcesses([pid])
                usleep(120_000)
                let exited = !termed.isEmpty && !dummy.isRunning
                steps.append(DryRunStepResult(
                    id: "dry_signal",
                    title: "2. 沙盒进程退出 (SIGTERM) 演练",
                    detail: exited
                        ? "测试进程 PID \(pid) 已响应 SIGTERM 干净退出，零残留"
                        : "测试进程 PID \(pid) 未在预期时间内退出",
                    passed: exited
                ))
            }
        }

        // Step 3: Proxy & CLI guard status
        let proxyInfo = "\(tunnelHealth.detectedProxyHost):\(tunnelHealth.detectedProxyPort)"
        let guardOk = tunnelHealth.proxyPortOpen
        steps.append(DryRunStepResult(
            id: "dry_guard",
            title: "3. 代理通道与保护策略核验",
            detail: guardOk
                ? "通道 \(proxyInfo) 连通正常；当前策略: \(settings.killSwitchAction.shortLabel)\(settings.killSwitchEnabled ? "（已激活）" : "（待开启总开关）")"
                : "代理 \(proxyInfo) 当前离线，实际使用时会立即触发断网阻断",
            passed: guardOk
        ))

        return DryRunReport(
            steps: steps,
            overallPassed: steps.allSatisfy(\.passed),
            executedAt: Date()
        )
    }
}
