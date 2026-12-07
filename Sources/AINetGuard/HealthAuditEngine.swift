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

        // 1. Local proxy port or pure-TUN channel online (+15)
        let isPureTun = !tunnelHealth.proxyPortOpen && tunnelHealth.shadowrocketTunnelUp
        let proxyPass = tunnelHealth.proxyPortOpen || tunnelHealth.shadowrocketTunnelUp
        let proxyTitle = isPureTun ? "代理端口 / 纯 TUN 隧道" : "本地代理端口监听"
        let proxyDetail: String
        if tunnelHealth.proxyPortOpen {
            proxyDetail = "\(tunnelHealth.detectedProxySource) (\(tunnelHealth.detectedProxyHost):\(tunnelHealth.detectedProxyPort)) 在线"
        } else if isPureTun {
            let iface = tunnelHealth.shadowrocketInterface ?? "utun"
            proxyDetail = "纯 TUN 虚拟隧道模式（\(iface) 已接管全网流量，无需本地代理端口）"
        } else {
            proxyDetail = "未检测到活跃本地代理端口 \(tunnelHealth.detectedProxyPort)"
        }
        items.append(HealthCheckItem(
            id: "proxy_port",
            title: proxyTitle,
            detail: proxyDetail,
            guidance: proxyPass ? nil : "① 启动代理或 VPN 客户端（Shadowrocket / Clash / Surflare 等），开启系统代理端口或 TUN 虚拟网卡 ② 点击「前往代理设置」核对。",
            points: proxyPass ? 15 : 0,
            maxPoints: 15,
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
            title: "VPN / TUN 虚拟网卡接管",
            detail: tunPass
                ? "已挂载 \(tunnelHealth.shadowrocketInterface ?? "utun") 接管默认路由"
                : "未检测到 VPN 默认路由隧道（请确认代理软件 TUN 模式开启）",
            guidance: tunPass ? nil : "① 在代理客户端开启「TUN / 增强模式」接管未走系统代理的进程 ② 开启后点击「重新体检」。",
            points: tunPass ? 15 : 0,
            maxPoints: 15,
            passed: tunPass,
            fixTitle: tunPass ? nil : (detectedProxyApp.map { "打开 \($0.name)" } ?? "系统网络"),
            fixAction: tunPass ? nil : (detectedProxyApp != nil ? .launchDetectedProxyApp : .openSystemNetworkSettings),
            secondaryTitle: (!tunPass && detectedProxyApp != nil) ? "系统网络" : nil,
            secondaryAction: (!tunPass && detectedProxyApp != nil) ? .openSystemNetworkSettings : nil
        ))

        // 3. Zero direct leaks (+20)
        let leakApps = snapshots.filter { $0.hasDirectLeak }
        let noLeaks = leakApps.isEmpty
        items.append(HealthCheckItem(
            id: "no_leaks",
            title: "零公网直连泄漏",
            detail: noLeaks
                ? "当前所有被监控 AI 应用均未发现公网直连"
                : "发现直连泄漏：\(leakApps.map { $0.config.name }.joined(separator: "、"))",
            guidance: noLeaks ? nil : "① 点击「查看泄漏」定位具体直连进程 ② 开启断网保护自动冻结泄漏，或生成防漏规则导入代理软件。",
            points: noLeaks ? 20 : 0,
            maxPoints: 20,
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
                return "发现直连 WebRTC/UDP 套接字：\(activeWebRTCLeakApps.joined(separator: "、"))"
            }
            if let wp = webRTCProbe {
                return wp.detail
            }
            return "未检测到 WebRTC/STUN UDP 直连泄漏"
        }()
        items.append(HealthCheckItem(
            id: "webrtc_leak",
            title: "WebRTC / UDP 防泄漏",
            detail: webRTCDetail,
            guidance: webRTCPass ? nil : "① 在代理软件开启 TUN + UDP 转发或禁用 QUIC/STUN 直连 ② 浏览器可关闭 WebRTC 本地/非代理 UDP 候选。",
            points: webRTCPass ? 10 : 0,
            maxPoints: 10,
            passed: webRTCPass,
            fixTitle: webRTCPass ? nil : (!activeWebRTCLeakApps.isEmpty ? "查看泄漏" : "重新测速"),
            fixAction: webRTCPass ? nil : (!activeWebRTCLeakApps.isEmpty ? .jumpToLeakSessions : .probeExitNow),
            secondaryTitle: webRTCPass ? nil : "生成防漏规则",
            secondaryAction: webRTCPass ? nil : .jumpToRules
        ))

        // 4. Exit IP baseline / geo-fence compliance (+15)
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
            exitDetail = geoViolations.first ?? "地理围栏违规"
            exitGuidance = "① 在代理软件切回合规地区节点后点「重新测速」 ② 或点「调整围栏」修改该应用的国家/IP 限制。"
            exitFixTitle = "调整围栏"
            exitFixAction = .openAppsSettings
            exitSecondaryTitle = "重新测速"
            exitSecondaryAction = .probeExitNow
        } else if hasBaseline {
            let matchOk = claudeProbe?.matchesExpected ?? false
            exitPoints = matchOk ? 15 : 0
            exitPass = matchOk
            exitDetail = matchOk
                ? "出口稳定锁定 \(claudeProbe?.ip ?? settings.expectedExitIP) (\(claudeProbe?.country ?? settings.expectedExitCountry))"
                : "出口偏离预期（当前 \(claudeProbe?.ip ?? "-") / \(claudeProbe?.country ?? "-")）"
            exitGuidance = matchOk ? nil : "① 核查代理节点是否发生切换 ② 若新节点可信点「更新基准」，否则切回原节点后重测。"
            exitFixTitle = matchOk ? nil : (claudeProbe?.ip != nil ? "更新基准" : "出口设置")
            exitFixAction = matchOk ? nil : (claudeProbe?.ip != nil ? .lockExitIP : .openProxySettings)
            exitSecondaryTitle = matchOk ? nil : (claudeProbe?.ip != nil ? "出口设置" : "重新测速")
            exitSecondaryAction = matchOk ? nil : (claudeProbe?.ip != nil ? .openProxySettings : .probeExitNow)
        } else {
            exitPoints = 10
            exitPass = true
            exitDetail = "尚未锁定基准 IP（建议锁定当前纯净出口以防节点漂移）"
            exitGuidance = "锁定当前纯净出口 IP/国家后，节点意外漂移或回国将立即标红提醒。"
            exitFixTitle = claudeProbe?.ip != nil ? "锁定当前 IP" : "立即测速"
            exitFixAction = claudeProbe?.ip != nil ? .lockExitIP : .probeExitNow
            exitSecondaryTitle = "手动设置"
            exitSecondaryAction = .openProxySettings
        }
        items.append(HealthCheckItem(
            id: "exit_baseline",
            title: "出口基准与地理围栏",
            detail: exitDetail,
            guidance: exitGuidance,
            points: exitPoints,
            maxPoints: 15,
            passed: exitPass,
            fixTitle: exitFixTitle,
            fixAction: exitFixAction,
            secondaryTitle: exitSecondaryTitle,
            secondaryAction: exitSecondaryAction
        ))

        // 5. Claude Code CLI bound to local proxy (+15)
        let cliBound = tunnelHealth.claudeSettingsBound
        let cliPass = cliBound || isPureTun
        let cliDetail: String
        if !cliPass {
            cliDetail = "~/.claude/settings.json 未死绑本地代理，VPN 关闭时终端 CLI 可能裸连"
        } else if tunnelHealth.claudeBoundToGuardProxy {
            let gPort = settings.guardProxyPort > 0 ? settings.guardProxyPort : 18999
            cliDetail = "~/.claude/settings.json 已死绑安全闸门 127.0.0.1:\(gPort) → \(tunnelHealth.detectedProxyHost):\(tunnelHealth.detectedProxyPort)（事前 0 漏网）"
        } else if !cliBound && isPureTun {
            cliDetail = "纯 TUN 模式下终端 CLI 经虚拟网卡接管，无需手动绑定端口（如需事前 0 漏网闸门，需使用提供本地代理端口的客户端）"
        } else {
            cliDetail = "~/.claude/settings.json 已死绑 127.0.0.1:\(tunnelHealth.detectedProxyPort)"
        }
        items.append(HealthCheckItem(
            id: "cli_bound",
            title: "Claude CLI 代理死绑防漏",
            detail: cliDetail,
            guidance: cliPass ? nil : "一键写入 ~/.claude/settings.json（自动豁免内网 NO_PROXY），防止 VPN 断开时终端 CLI 裸连。",
            points: cliPass ? 15 : 0,
            maxPoints: 15,
            passed: cliPass,
            fixTitle: cliPass ? nil : "一键死绑 CLI",
            fixAction: cliPass ? nil : .bindClaudeCLI,
            secondaryTitle: cliPass ? nil : "断网设置",
            secondaryAction: cliPass ? nil : .openKillSwitchSettings
        ))

        // 6. macOS Application Firewall (+10)
        let fwOut = SystemCollectors.runTool(
            "/usr/libexec/ApplicationFirewall/socketfilterfw",
            args: ["--getglobalstate"],
            timeout: 2.0
        )
        let fwEnabled = fwOut.contains("State = 1") || fwOut.contains("State = 2") || fwOut.lowercased().contains("enabled")
        items.append(HealthCheckItem(
            id: "macos_firewall",
            title: "macOS 系统防火墙保护",
            detail: fwEnabled
                ? "系统防火墙已开启，局域网无法扫描蹭用本地代理端口"
                : "系统防火墙未开启，同局域网设备可能访问你的代理共享端口",
            guidance: fwEnabled ? nil : "在打开的「系统设置 → 网络 → 防火墙」中开启开关，阻止同局域网设备扫描本地代理端口。",
            points: fwEnabled ? 10 : 0,
            maxPoints: 10,
            passed: fwEnabled,
            fixTitle: fwEnabled ? nil : "前往防火墙设置",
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
                ? "① 在 Shadowrocket「设置 → DNS」删掉 system 与国内 DNS，只填海外加密 DNS（如 https://1.1.1.1/dns-query） ② 关闭「回退到系统 DNS」并重开开关 ③ 浏览器关闭「使用当前服务商的安全 DNS」。"
                : "① 在代理软件 DNS 设置中移除国内与系统 DNS，改用海外加密 DNS（DoH）或开启 Fake-IP ② 浏览器关闭「使用当前服务商的安全 DNS」后重新检测。"
        )
        let dnsFixTitle: String? = !dnsLeaked ? nil : (detectedProxyApp.map { "打开 \($0.name)" } ?? "重新测速")
        let dnsFixAction: HealthFixAction? = !dnsLeaked ? nil : (detectedProxyApp != nil ? .launchDetectedProxyApp : .probeExitNow)
        let dnsSecTitle: String? = (!dnsLeaked || detectedProxyApp == nil) ? nil : "重新测速"
        let dnsSecAction: HealthFixAction? = (!dnsLeaked || detectedProxyApp == nil) ? nil : .probeExitNow
        items.append(HealthCheckItem(
            id: "dns_leak",
            title: "DNS 防泄露",
            detail: dnsLeakProbe?.detail ?? "等待测速或点击「重新体检」检测 DNS 解析出口",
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
            localIP: "172.16.12.40",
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
                ? "成功识别 172.16.12.40 → 160.79.104.10:443 为直连泄漏 (directLeak)"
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
