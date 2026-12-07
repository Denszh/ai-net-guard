import Darwin
import Foundation

private nonisolated(unsafe) var tuiSignalExit: sig_atomic_t = 0
private nonisolated(unsafe) var tuiSignalResize: sig_atomic_t = 0

private func handleTUIExitSignal(_ sig: Int32) {
    tuiSignalExit = 1
}

private func handleTUIResizeSignal(_ sig: Int32) {
    tuiSignalResize = 1
}

enum InteractiveTUI {
    enum Tab: Int, CaseIterable {
        case overview = 1
        case audit = 2
        case rules = 3
        case dryRun = 4
    }

    enum KeyEvent: Equatable {
        case char(Character)
        case up
        case down
        case left
        case right
        case enter
        case ctrlC
        case escape
    }

    static func run(initialTab: Tab = .overview, arguments: [String] = CommandLine.arguments) -> Int32 {
        // Non-TTY stdin/stdout gracefully degrades to a static snapshot card.
        if isatty(STDIN_FILENO) == 0 || isatty(STDOUT_FILENO) == 0 {
            let style = TerminalStyle.auto(arguments: arguments)
            print(CLIRunner.statusOutput(asJSON: false, probeExit: true, style: style))
            return 0
        }

        var originalTermios = termios()
        guard tcgetattr(STDIN_FILENO, &originalTermios) == 0 else {
            let style = TerminalStyle.auto(arguments: arguments)
            print(CLIRunner.statusOutput(asJSON: false, probeExit: true, style: style))
            return 0
        }

        var rawTermios = originalTermios
        rawTermios.c_lflag &= ~UInt(ICANON | ECHO)
        rawTermios.c_iflag &= ~UInt(IXON)
        // Non-blocking read via poll()
        withUnsafeMutableBytes(of: &rawTermios.c_cc) { ptr in
            ptr[Int(VMIN)] = 0
            ptr[Int(VTIME)] = 0
        }
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &rawTermios)

        tuiSignalExit = 0
        tuiSignalResize = 0
        let prevSIGINT = signal(SIGINT, handleTUIExitSignal)
        let prevSIGTERM = signal(SIGTERM, handleTUIExitSignal)
        let prevSIGWINCH = signal(SIGWINCH, handleTUIResizeSignal)

        writeStdout("\u{1B}[?1049h\u{1B}[?25l")
        defer {
            _ = tcsetattr(STDIN_FILENO, TCSAFLUSH, &originalTermios)
            writeStdout("\u{1B}[?25h\u{1B}[0m\u{1B}[?1049l")
            signal(SIGINT, prevSIGINT)
            signal(SIGTERM, prevSIGTERM)
            signal(SIGWINCH, prevSIGWINCH)
        }

        var activeTab = initialTab
        var selectedAppIndex = 0
        var expandedAppId: String? = nil
        var selectedAuditIndex = 0
        var selectedRuleFormatIndex = 0
        var lastDryRunReport: DryRunReport? = nil
        var toastMessage: String? = nil
        var toastExpiresAt = Date.distantPast

        let formats = RuleClientFormat.allCases
        var payload = CLIRunner.collectAuditPayload(probeExit: true)
        var lastSnapshotAt = Date()
        var lastProbeAt = Date()
        var dirty = true

        let setToast: (String) -> Void = { msg in
            toastMessage = msg
            toastExpiresAt = Date().addingTimeInterval(4.0)
        }

        while tuiSignalExit == 0 {
            let now = Date()
            if toastMessage != nil && now > toastExpiresAt {
                toastMessage = nil
                dirty = true
            }

            if tuiSignalResize != 0 {
                tuiSignalResize = 0
                dirty = true
            }

            if now.timeIntervalSince(lastSnapshotAt) >= 3.0 {
                let shouldProbe = now.timeIntervalSince(lastProbeAt) >= 15.0
                payload = CLIRunner.collectAuditPayload(probeExit: shouldProbe, cachedProbe: shouldProbe ? nil : payload.claudeProbe)
                lastSnapshotAt = Date()
                if shouldProbe {
                    lastProbeAt = lastSnapshotAt
                }
                dirty = true
            }

            if dirty {
                let baseStyle = TerminalStyle.auto(arguments: arguments)
                let size = TerminalStyle.terminalSize()
                let frameStyle = TerminalStyle(
                    colorEnabled: arguments.contains("--no-color") ? false : true,
                    isTTY: true,
                    columns: max(74, size.columns),
                    rows: max(20, size.rows)
                )
                _ = baseStyle
                let frame = renderFrame(
                    tab: activeTab,
                    payload: payload,
                    selectedAppIndex: selectedAppIndex,
                    expandedAppId: expandedAppId,
                    selectedAuditIndex: selectedAuditIndex,
                    ruleFormat: formats[selectedRuleFormatIndex % formats.count],
                    dryRunReport: lastDryRunReport,
                    toast: toastMessage,
                    style: frameStyle
                )
                // Synchronized frame output (DEC Mode 2026) prevents flicker across modern terminals.
                writeStdout("\u{1B}[?2026h\u{1B}[H\u{1B}[2J" + frame + "\u{1B}[?2026l")
                dirty = false
            }

            guard let key = pollKey(timeoutMs: 120) else {
                continue
            }

            switch key {
            case .ctrlC:
                tuiSignalExit = 1
            case .char("q"), .char("Q"):
                tuiSignalExit = 1
            case .char("1"):
                activeTab = .overview
                dirty = true
            case .char("2"):
                activeTab = .audit
                dirty = true
            case .char("3"):
                activeTab = .rules
                dirty = true
            case .char("4"):
                activeTab = .dryRun
                dirty = true
            case .char("r"), .char("R"):
                payload = CLIRunner.collectAuditPayload(probeExit: true)
                lastSnapshotAt = Date()
                lastProbeAt = lastSnapshotAt
                setToast("已刷新状态并完成出口 IP 实时探测")
                dirty = true
            case .char("k"), .char("K"):
                let nextState = !payload.settings.killSwitchEnabled
                let res = CLIRunner.runFixCommand(args: ["kill-switch", nextState ? "--on" : "--off"])
                payload = CLIRunner.collectAuditPayload(probeExit: false, cachedProbe: payload.claudeProbe)
                setToast(res.output)
                dirty = true
            case .char("l"), .char("L"):
                let res = CLIRunner.runFixCommand(args: ["lock-exit"])
                payload = CLIRunner.collectAuditPayload(probeExit: true)
                lastSnapshotAt = Date()
                lastProbeAt = lastSnapshotAt
                setToast(res.output)
                dirty = true
            case .up:
                if activeTab == .overview && !payload.snapshots.isEmpty {
                    selectedAppIndex = (selectedAppIndex - 1 + payload.snapshots.count) % payload.snapshots.count
                    dirty = true
                } else if activeTab == .audit && !payload.report.items.isEmpty {
                    selectedAuditIndex = (selectedAuditIndex - 1 + payload.report.items.count) % payload.report.items.count
                    dirty = true
                }
            case .down:
                if activeTab == .overview && !payload.snapshots.isEmpty {
                    selectedAppIndex = (selectedAppIndex + 1) % payload.snapshots.count
                    dirty = true
                } else if activeTab == .audit && !payload.report.items.isEmpty {
                    selectedAuditIndex = (selectedAuditIndex + 1) % payload.report.items.count
                    dirty = true
                }
            case .left:
                if activeTab == .rules {
                    selectedRuleFormatIndex = (selectedRuleFormatIndex - 1 + formats.count) % formats.count
                    dirty = true
                }
            case .right:
                if activeTab == .rules {
                    selectedRuleFormatIndex = (selectedRuleFormatIndex + 1) % formats.count
                    dirty = true
                }
            case .enter:
                if activeTab == .overview && !payload.snapshots.isEmpty {
                    let currentId = payload.snapshots[min(selectedAppIndex, payload.snapshots.count - 1)].id
                    expandedAppId = (expandedAppId == currentId) ? nil : currentId
                    dirty = true
                }
            case .char("f"), .char("F"):
                if activeTab == .audit && !payload.report.items.isEmpty {
                    let idx = min(selectedAuditIndex, payload.report.items.count - 1)
                    let item = payload.report.items[idx]
                    let fixMsg = applyQuickFixForAuditItem(item, health: payload.health)
                    payload = CLIRunner.collectAuditPayload(probeExit: true)
                    lastSnapshotAt = Date()
                    lastProbeAt = lastSnapshotAt
                    setToast(fixMsg)
                    dirty = true
                }
            case .char("c"), .char("C"):
                if activeTab == .rules {
                    let fmt = formats[selectedRuleFormatIndex % formats.count]
                    let rulesText = buildRulesForCurrentSettings(format: fmt, settings: payload.settings)
                    if copyToClipboard(rulesText) {
                        setToast("已复制 \(fmt.rawValue) 规则到剪贴板（\(rulesText.count) 字符）")
                    } else {
                        setToast("剪贴板复制失败，请检查 pbcopy")
                    }
                    dirty = true
                }
            case .char("d"), .char("D"):
                if activeTab == .dryRun {
                    lastDryRunReport = HealthAuditEngine.runKillSwitchDryRun(
                        settings: payload.settings,
                        tunnelHealth: payload.health
                    )
                    setToast(lastDryRunReport?.overallPassed == true ? "断网保护沙盒演练全部通过" : "沙盒演练发现异常项")
                    dirty = true
                }
            case .escape:
                if activeTab == .overview && expandedAppId != nil {
                    expandedAppId = nil
                    dirty = true
                }
            default:
                break
            }
        }
        return 0
    }

    // MARK: - Rendering

    private static func renderFrame(
        tab: Tab,
        payload: CLIAuditPayload,
        selectedAppIndex: Int,
        expandedAppId: String?,
        selectedAuditIndex: Int,
        ruleFormat: RuleClientFormat,
        dryRunReport: DryRunReport?,
        toast: String?,
        style: TerminalStyle
    ) -> String {
        let width = min(110, max(74, style.columns - 4))
        let overall = computeOverallStatus(payload: payload)
        let nowStr = timeString(Date())
        let statusStr = style.statusBadge(for: overall) + style.dim("  \(nowStr)")

        let tabItems: [(Tab, String)] = [
            (.overview, "1 看板"),
            (.audit, "2 体检(\(payload.report.score)分)"),
            (.rules, "3 规则生成"),
            (.dryRun, "4 演练")
        ]
        let tabsLine = tabItems.map { item, label in
            if item == tab {
                return style.boldBrand("[\(label)]")
            }
            return style.muted(" \(label) ")
        }.joined(separator: "  ")
        let proxyBadge = payload.health.proxyPortOpen
            ? style.green("\(payload.health.detectedProxySource):\(payload.health.detectedProxyPort)")
            : style.red("代理离线:\(payload.health.detectedProxyPort)")
        let navLine = TerminalUI.padRight(tabsLine, width: max(10, width - 4 - TerminalUI.displayWidth(proxyBadge))) + proxyBadge

        let headerCard = TerminalUI.renderCard(
            title: "AI NetGuard v\(CLIRunner.version)",
            rightBadge: statusStr,
            lines: [navLine],
            width: width,
            tone: overall == .leak ? .red : (overall == .warning ? .amber : .brand),
            style: style
        )

        var sections: [String] = [headerCard]

        switch tab {
        case .overview:
            sections.append(renderOverviewBody(
                payload: payload,
                selectedIndex: selectedAppIndex,
                expandedAppId: expandedAppId,
                width: width,
                style: style
            ))
        case .audit:
            sections.append(renderAuditBody(
                payload: payload,
                selectedIndex: selectedAuditIndex,
                width: width,
                style: style
            ))
        case .rules:
            sections.append(renderRulesBody(
                format: ruleFormat,
                settings: payload.settings,
                width: width,
                maxRows: max(8, style.rows - 14),
                style: style
            ))
        case .dryRun:
            sections.append(renderDryRunBody(
                report: dryRunReport,
                settings: payload.settings,
                health: payload.health,
                width: width,
                style: style
            ))
        }

        if let toast, !toast.isEmpty {
            sections.append("  " + style.boldGreen("✓ \(toast)"))
        }

        let footerHint: String
        switch tab {
        case .overview:
            footerHint = "[1-4] 切视图  [↑/↓] 选应用  [Enter] 展开连接  [r] 测速  [k] 断网锁  [l] 锁出口  [q] 退出"
        case .audit:
            footerHint = "[1-4] 切视图  [↑/↓] 选体检项  [f] 修复当前项  [r] 重新体检  [q] 退出"
        case .rules:
            footerHint = "[1-4] 切视图  [←/→] 切VPN格式(7种)  [c] 复制规则到剪贴板  [q] 退出"
        case .dryRun:
            footerHint = "[1-4] 切视图  [d] 执行3步沙盒演练  [k] 切换断网策略  [q] 退出"
        }
        sections.append("  " + style.dim(TerminalUI.truncate(footerHint, maxWidth: width, style: style)))

        return sections.joined(separator: "\n")
    }

    private static func renderOverviewBody(
        payload: CLIAuditPayload,
        selectedIndex: Int,
        expandedAppId: String?,
        width: Int,
        style: TerminalStyle
    ) -> String {
        let proxyText = payload.health.proxyPortOpen
            ? style.green("● 在线") + " \(payload.health.detectedProxyHost):\(payload.health.detectedProxyPort) " + style.dim("(\(payload.health.detectedProxySource))")
            : style.red("✖ 离线") + " \(payload.health.detectedProxyHost):\(payload.health.detectedProxyPort)"
        let tunText = payload.health.activeTunnels.isEmpty
            ? style.amber("○ 未检测到 VPN TUN")
            : style.brand("● ") + payload.health.activeTunnels.map { "\($0.label):\($0.interface)" }.joined(separator: " · ")

        let exitText: String
        if let p = payload.claudeProbe, let ip = p.ip, !ip.isEmpty {
            let geo = [p.country, p.colo].compactMap { $0 }.joined(separator: "/")
            let latency = p.latencyMs.map { "\($0)ms" } ?? "-"
            let matchBadge: String
            if let matches = p.matchesExpected {
                matchBadge = matches ? style.green("(匹配基准 ✓)") : style.red("(偏离预期 ✖)")
            } else {
                matchBadge = style.dim("(未锁基准)")
            }
            exitText = style.green("● \(geo)") + " \(ip)  \(latency) \(matchBadge)"
        } else if !payload.health.proxyPortOpen {
            exitText = style.dim("─ 代理离线，未探测")
        } else {
            exitText = style.amber("▲ \(payload.claudeProbe?.error ?? "未探测")")
        }

        let protectText = (payload.settings.killSwitchEnabled
            ? style.green("● 断网锁: \(payload.settings.killSwitchAction.shortLabel)")
            : style.amber("○ 断网锁: 关闭"))
            + style.dim(" · ")
            + (payload.settings.killSwitchOnExitIPDrift ? style.brand("IP漂移联动: 开") : style.dim("IP漂移联动: 关"))
            + style.dim(" · ")
            + (payload.health.claudeSettingsBound ? style.green("CLI: 已死绑") : style.amber("CLI: 未死绑"))

        let summaryCard = TerminalUI.renderCard(
            title: "网络通道与出口基准",
            lines: [
                "\(style.dim("本地代理"))  \(proxyText)",
                "\(style.dim("活动隧道"))  \(tunText)",
                "\(style.dim("当前出口"))  \(exitText)",
                "\(style.dim("防护策略"))  \(protectText)"
            ],
            width: width,
            tone: .muted,
            style: style
        )

        let snaps = payload.snapshots
        let clampedSel = snaps.isEmpty ? 0 : min(selectedIndex, snaps.count - 1)
        let columns: [TerminalUI.TableColumn] = [
            .init("应用"),
            .init("状态"),
            .init("路由通道"),
            .init("代理/节点"),
            .init("风控策略"),
            .init("连接数", rightAligned: true)
        ]

        var rows: [[String]] = []
        for (idx, snap) in snaps.enumerated() {
            let prefix = idx == clampedSel ? style.boldBrand("▸ ") : "  "
            let appCell = prefix + (idx == clampedSel ? style.bold(snap.config.name) : snap.config.name)
            let stateCell = snap.isRunning
                ? style.green("● \(snap.pids.count) pid")
                : style.dim("○ 未运行")
            let routeCell: String
            if let drift = snap.exitIPDriftMessage, !drift.isEmpty {
                routeCell = style.boldRed("✖ IP漂移!")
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

            let riskCell = CLIRunner.formatRiskPolicy(snap.config, style: style)
            let connCell = "\(snap.connections.count)"
            rows.append([appCell, stateCell, routeCell, proxyCell, riskCell, connCell])
        }

        let table = TerminalUI.renderTable(columns: columns, rows: rows, style: style)
        var blocks = [summaryCard, "", table]

        if let expandedAppId, let target = snaps.first(where: { $0.id == expandedAppId }) {
            var detailLines: [String] = []
            detailLines.append("\(style.dim("PIDs:")) \(target.pids.isEmpty ? "无活跃进程" : target.pids.map(String.init).joined(separator: ", "))   \(style.dim("探测URL:")) \(target.config.probeURL)")
            if let drift = target.exitIPDriftMessage {
                detailLines.append(style.red("IP 漂移告警: \(drift)"))
            }
            if let geo = target.geoViolationMessage {
                detailLines.append(style.red("围栏告警: \(geo)"))
            }
            if target.connections.isEmpty {
                detailLines.append(style.dim("当前无活跃公网/代理连接记录"))
            } else {
                for conn in target.connections.prefix(5) {
                    let line = "\(conn.processName)(\(conn.pid)) \(conn.proto) \(conn.remoteEndpoint)  [\(conn.routeKind.shortLabel)]"
                    detailLines.append(conn.routeKind == .directLeak ? style.red(line) : line)
                }
            }
            blocks.append("")
            blocks.append(TerminalUI.renderCard(
                title: "\(target.config.name) 连接与风控详情",
                rightBadge: style.dim("Esc 收起"),
                lines: detailLines,
                width: width,
                tone: .brand,
                style: style
            ))
        }
        return blocks.joined(separator: "\n")
    }

    private static func renderAuditBody(
        payload: CLIAuditPayload,
        selectedIndex: Int,
        width: Int,
        style: TerminalStyle
    ) -> String {
        let report = payload.report
        let grade = TerminalUI.gradeFor(score: report.score)
        let bar = TerminalUI.renderProgressBar(score: report.score, width: 22, style: style)
        let passCount = report.items.filter { $0.passed && $0.points == $0.maxPoints }.count
        let pendingCount = report.items.count - passCount

        let gradeStyled = report.score >= 90 ? style.boldGreen("Grade \(grade.letter) · \(grade.label)")
            : (report.score >= 70 ? style.boldBrand("Grade \(grade.letter) · \(grade.label)")
               : style.boldRed("Grade \(grade.letter) · \(grade.label)"))

        let headerCard = TerminalUI.renderCard(
            title: "安全体检评分",
            rightBadge: gradeStyled,
            lines: [
                "\(bar)  \(style.bold("\(report.score) / 100"))",
                "\(style.dim("检查通道"))  \(payload.health.detectedProxySource) (\(payload.health.detectedProxyHost):\(payload.health.detectedProxyPort))   \(style.dim("结果:")) \(style.green("\(passCount) 项满分")) · \(pendingCount == 0 ? style.green("0 项待优化") : style.amber("\(pendingCount) 项可加强"))"
            ],
            width: width,
            tone: report.score >= 90 ? .green : (report.score >= 70 ? .brand : .amber),
            style: style
        )

        var listLines: [String] = []
        let clampedSel = report.items.isEmpty ? 0 : min(selectedIndex, report.items.count - 1)
        for (idx, item) in report.items.enumerated() {
            let isSel = idx == clampedSel
            let cursor = isSel ? style.boldBrand("▸ ") : "  "
            let badge: String
            if item.passed && item.points == item.maxPoints {
                badge = style.green("[PASS]")
            } else if item.passed {
                badge = style.amber("[WARN]")
            } else {
                badge = style.red("[FAIL]")
            }
            let scorePart = style.dim("(\(item.points)/\(item.maxPoints))")
            let title = isSel ? style.bold(item.title) : item.title
            listLines.append("\(cursor)\(badge) \(title) \(scorePart) — \(item.detail)")
            if isSel, let g = item.guidance, !g.isEmpty {
                for wrapped in TerminalUI.wrapLines("指引: \(g)", maxWidth: width - 10) {
                    listLines.append("      " + style.brand(wrapped))
                }
                if let fixTitle = item.fixTitle {
                    listLines.append("      " + style.amber("按 [f] 执行推荐操作: \(fixTitle)"))
                }
            }
        }

        let itemsCard = TerminalUI.renderCard(
            title: "6 项安全检查明细 (↑/↓ 选择 · f 修复当前项)",
            lines: listLines,
            width: width,
            tone: .muted,
            style: style
        )
        return headerCard + "\n\n" + itemsCard
    }

    private static func renderRulesBody(
        format: RuleClientFormat,
        settings: AppSettings,
        width: Int,
        maxRows: Int,
        style: TerminalStyle
    ) -> String {
        let formatTabs = RuleClientFormat.allCases.map { fmt in
            fmt == format ? style.boldBrand("[\(fmt.rawValue)]") : style.muted(fmt.rawValue)
        }.joined(separator: "  ")

        let rulesText = buildRulesForCurrentSettings(format: format, settings: settings)
        let rawLines = rulesText.components(separatedBy: .newlines)
        let previewLimit = max(6, min(14, maxRows - 4))
        var previewLines: [String] = [
            "\(style.dim("客户端:")) \(formatTabs)",
            style.dim(String(repeating: "─", count: max(20, width - 6)))
        ]
        for line in rawLines.prefix(previewLimit) {
            previewLines.append(line.hasPrefix("#") ? style.dim(line) : line)
        }
        if rawLines.count > previewLimit {
            previewLines.append(style.muted("… 共 \(rawLines.count) 行（按 [c] 复制完整规则到剪贴板）"))
        }

        return TerminalUI.renderCard(
            title: "防漏分流规则生成器 (\(format.rawValue))",
            rightBadge: style.brand(".\(format.fileExtension)"),
            lines: previewLines,
            width: width,
            tone: .brand,
            style: style
        )
    }

    private static func renderDryRunBody(
        report: DryRunReport?,
        settings: AppSettings,
        health: TunnelHealth,
        width: Int,
        style: TerminalStyle
    ) -> String {
        var lines: [String] = [
            "\(style.dim("当前保护策略:")) \(settings.killSwitchEnabled ? style.green("已开启") : style.amber("未开启")) · \(settings.killSwitchAction.displayName)",
            "\(style.dim("检测代理通道:")) \(health.detectedProxyHost):\(health.detectedProxyPort) (\(health.proxyPortOpen ? style.green("在线") : style.red("离线")))",
            ""
        ]

        if let report {
            for step in report.steps {
                let mark = step.passed ? style.green("✓ PASS") : style.red("✖ FAIL")
                lines.append("\(mark)  \(style.bold(step.title))")
                lines.append("        \(step.detail)")
            }
        } else {
            lines.append(style.brand("按 [d] 立即执行无破坏 3 步沙盒演练："))
            lines.append("  1. 校验分类器识别直连泄漏流量能力")
            lines.append("  2. 拉起无害 /bin/sleep 沙盒进程，验证 SIGSTOP 冻结与 SIGCONT 恢复")
            lines.append("  3. 核验代理端口连通性与保护总开关状态")
        }

        return TerminalUI.renderCard(
            title: "Kill Switch 断网保护沙盒演练",
            rightBadge: report.map { $0.overallPassed ? style.boldGreen("全部通过") : style.boldRed("存在异常") },
            lines: lines,
            width: width,
            tone: report?.overallPassed == false ? .red : .muted,
            style: style
        )
    }

    // MARK: - Helpers

    private static func computeOverallStatus(payload: CLIAuditPayload) -> OverallStatus {
        if payload.snapshots.contains(where: { $0.hasDirectLeak || $0.exitIPDriftMessage != nil }) {
            return .leak
        }
        if !payload.health.proxyPortOpen || payload.snapshots.contains(where: { $0.geoViolationMessage != nil }) {
            return .warning
        }
        return .safe
    }

    private static func applyQuickFixForAuditItem(_ item: HealthCheckItem, health: TunnelHealth) -> String {
        switch item.fixAction {
        case .enableKillSwitch:
            return CLIRunner.runFixCommand(args: ["kill-switch", "--on", "--action", "freeze"]).output
        case .bindClaudeCLI:
            return CLIRunner.runFixCommand(args: ["claude-cli"]).output
        case .lockExitIP:
            return CLIRunner.runFixCommand(args: ["lock-exit"]).output
        case .openProxySettings:
            return CLIRunner.runFixCommand(args: ["proxy", "--auto"]).output
        case .openFirewallSettings:
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall"]
            try? p.run()
            return "已打开 macOS 防火墙设置页面，请在系统设置中开启防火墙"
        case .openSystemDateTimeSettings:
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["x-apple.systempreferences:com.apple.Date-Time-Settings.extension"]
            try? p.run()
            return "已打开「系统设置 → 日期与时间」，请核对时区与出口地区是否一致"
        case .launchDetectedProxyApp:
            if let app = RuleGenerator.preferredProxyApp(for: health) {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                p.arguments = [app.path]
                try? p.run()
                return "已启动 \(app.name)，请在客户端中开启 TUN / 增强模式"
            }
            return "未检测到已安装的代理客户端，请手动启动代理软件"
        default:
            return "该项无需自动修改（或请用 CLI 参数配置）"
        }
    }

    private static func buildRulesForCurrentSettings(format: RuleClientFormat, settings: AppSettings) -> String {
        var perService: [RuleServiceGroup: String] = [:]
        for app in settings.monitoredApps {
            let pol = app.customPolicyName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pol.isEmpty else { continue }
            if let svc = CLIRunner.parseServiceGroup(app.id) {
                perService[svc] = pol
            } else if app.id == "antigravity" || app.id == "gemini-cli" {
                perService[.gemini] = pol
            } else if app.id == "chatgpt" || app.id == "codex-cli" {
                perService[.openai] = pol
            }
        }
        return RuleGenerator.generate(
            format: format,
            services: [.claude, .openai, .cursor, .gemini],
            policyName: "PROXY",
            perServicePolicies: perService
        )
    }

    private static func copyToClipboard(_ text: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pbcopy")
        let pipe = Pipe()
        process.standardInput = pipe
        do {
            try process.run()
            if let data = text.data(using: .utf8) {
                pipe.fileHandleForWriting.write(data)
            }
            pipe.fileHandleForWriting.closeFile()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    private static func timeString(_ date: Date) -> String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df.string(from: date)
    }

    private static func writeStdout(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        FileHandle.standardOutput.write(data)
    }

    private static func pollKey(timeoutMs: Int32) -> KeyEvent? {
        var fds = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        let ready = Darwin.poll(&fds, 1, timeoutMs)
        if ready <= 0 || (fds.revents & Int16(POLLIN)) == 0 {
            return nil
        }

        var buffer = [UInt8](repeating: 0, count: 16)
        let count = Darwin.read(STDIN_FILENO, &buffer, buffer.count)
        guard count > 0 else { return nil }
        return parseKeyBytes(Array(buffer.prefix(count)))
    }

    static func parseKeyBytes(_ bytes: [UInt8]) -> KeyEvent? {
        guard let first = bytes.first else { return nil }
        if first == 0x03 { return .ctrlC }
        if first == 0x0D || first == 0x0A { return .enter }
        if first == 0x1B {
            if bytes.count >= 3 && bytes[1] == 0x5B {
                switch bytes[2] {
                case 0x41: return .up
                case 0x42: return .down
                case 0x43: return .right
                case 0x44: return .left
                default: return .escape
                }
            }
            return .escape
        }
        if let scalar = UnicodeScalar(Int(first)) {
            return .char(Character(scalar))
        }
        return nil
    }
}
