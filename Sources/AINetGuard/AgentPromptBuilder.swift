import Foundation

enum AgentPromptBuilder {
    static var resolvedExecutablePath: String {
        let fm = FileManager.default
        let systemBundle = "/Applications/AINetGuard.app/Contents/MacOS/AINetGuard"
        if fm.isExecutableFile(atPath: systemBundle) {
            return systemBundle
        }
        let userBundle = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/AINetGuard.app/Contents/MacOS/AINetGuard").path
        if fm.isExecutableFile(atPath: userBundle) {
            return userBundle
        }
        return Bundle.main.executablePath ?? systemBundle
    }

    static var cliInstallDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin", isDirectory: true)
    }

    static var cliSymlinkURL: URL {
        cliInstallDir.appendingPathComponent("ai-netguard")
    }

    static func isCLIInstalled() -> Bool {
        FileManager.default.isExecutableFile(atPath: cliSymlinkURL.path)
    }

    static func preferredCLICommand() -> String {
        isCLIInstalled() ? "ai-netguard" : "\"\(resolvedExecutablePath)\""
    }

    static func installCLI(dir: URL = cliInstallDir) -> Result<String, Error> {
        let fm = FileManager.default
        let target = resolvedExecutablePath
        let linkURL = dir.appendingPathComponent("ai-netguard")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: linkURL.path) || (try? fm.attributesOfItem(atPath: linkURL.path)) != nil {
                try fm.removeItem(at: linkURL)
            }
            try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: target)
            let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
            let inPath = pathEnv.split(separator: ":").contains { String($0) == dir.path }
            if inPath {
                return .success("已安装 CLI 软链到 \(linkURL.path) → \(target)")
            } else {
                return .success("已安装 CLI 软链到 \(linkURL.path)（如终端找不到命令，请将 \(dir.path) 加入 PATH）")
            }
        } catch {
            return .failure(error)
        }
    }

    static func mcpJSONSnippet() -> String {
        let exe = resolvedExecutablePath
        return """
        {
          "mcpServers": {
            "ai-netguard": {
              "command": "\(exe)",
              "args": ["mcp"]
            }
          }
        }
        """
    }

    static func claudeMCPAddCommand() -> String {
        "claude mcp add ai-netguard -- \"\(resolvedExecutablePath)\" mcp"
    }

    static func agentBootstrapPrompt() -> String {
        let exe = resolvedExecutablePath
        return """
        请帮我配置 AI NetGuard 的 CLI 工具和 MCP Server，并完成一次网络防漏安全体检与修复：

        1. 安装命令行工具软链（确保 ~/.local/bin 在 PATH 中）：
        ```bash
        "\(exe)" install-cli
        ```
        2. 如本机使用 Claude Code / Cursor，请接入 MCP Server：
        ```bash
        \(claudeMCPAddCommand())
        ```
        （或将以下配置写入 MCP 配置文件：`{"mcpServers":{"ai-netguard":{"command":"\(exe)","args":["mcp"]}}}`）
        3. 如需一键初始化 Claude 防封网络环境（校验静态 ISP 出口 + 锁IP防漂移 + 断网保护 + CLI 死绑），先预览检查：
        ```bash
        "\(exe)" setup claude --dry-run --json
        ```
        4. 检查通过后应用配置并做全量复核：
        ```bash
        "\(exe)" setup claude --yes
        "\(exe)" audit --json
        "\(exe)" dry-run --json
        ```
        """
    }

    static func claudeOnboardingPrompt(
        health: TunnelHealth,
        settings: AppSettings,
        probe: ExitProbeResult?
    ) -> String {
        let exe = resolvedExecutablePath
        let cmd = preferredCLICommand()
        let exitDesc = probe?.ip.map { "\($0) (\(probe?.country ?? "?"))" } ?? "尚未探测"

        var lines: [String] = []
        lines.append("请作为我的 macOS 网络防风控助手，使用 AI NetGuard 帮我首次配好安全、防封号的 Claude 网络环境。")
        lines.append("")
        lines.append("【Claude 网络硬性要求】")
        lines.append("1. 必须使用受支持国家（如 JP/US/SG/UK）的 **静态住宅 / 静态 ISP IP**，避免频繁换 IP 或高危数据中心机房 IP。")
        lines.append("2. Claude 进程与 CLI 必须走显式本地代理死绑 + 同国家换 IP 自动冻结断网保护。")
        lines.append("")
        lines.append("当前环境：代理 \(health.detectedProxySource) (\(health.detectedProxyHost):\(health.detectedProxyPort)，\(health.proxyPortOpen ? "在线" : "离线"))，当前出口 \(exitDesc)。")
        lines.append("")
        lines.append("【第 1 步：确认 CLI / MCP 可用并检查当前出口 ISP 质量】")
        lines.append("```bash")
        if !isCLIInstalled() {
            lines.append("\"\(exe)\" install-cli")
        }
        lines.append("# 如果使用 MCP，也可以直接调用 setup_claude_guard(dry_run: true)")
        lines.append("\(cmd) setup claude --dry-run --json")
        lines.append("```")
        lines.append("")
        lines.append("【第 2 步：请与我确认后再执行正式配置】")
        lines.append("- 如果上一步显示当前出口属于机房 IP 或不支持地区，请暂停并提醒我先在代理客户端切换到静态住宅/ISP 节点后再继续。")
        lines.append("- 执行前请向我确认两件事：")
        lines.append("  1) 我打算长期固定给 Claude 使用的代理客户端「静态 ISP 节点/策略组名」（如 `PROXY` 或 `JP-ISP`）；")
        lines.append("  2) 其他 AI 工具（如 Antigravity / Cursor）是否需要分流到不同国家节点（如 `US-Node`）。")
        lines.append("")
        lines.append("【第 3 步：一键应用并验证】")
        lines.append("```bash")
        lines.append("\(cmd) setup claude --yes   # 可附加 --policy <节点名> --countries JP")
        if settings.monitoredApps.contains(where: { $0.id == "antigravity" }) {
            lines.append("# 若 Antigravity 等需走不同节点，可运行: \(cmd) fix app-proxy --app antigravity --clear --policy <节点名>")
        }
        lines.append("\(cmd) rules --format shadowrocket --services claude,openai,cursor,gemini  # 按实际客户端替换 --format")
        lines.append("\(cmd) audit")
        lines.append("\(cmd) dry-run")
        lines.append("```")
        lines.append("- **Shadowrocket 注意**：请将规则粘贴到 Shadowrocket「配置 → 模块」作为独立模块启用，**严禁直接修改、覆盖或替换用户当前启用的主配置文件（`.conf`，不论其文件名是什么）**，也不要把单应用规则写入主 `.conf`。")
        lines.append("说明：修改前会自动备份，不满意可随时运行 `\(cmd) fix undo` 还原。")
        return lines.joined(separator: "\n")
    }

    static func onboardingRulePrompt(
        format: RuleClientFormat,
        policyName: String,
        services: Set<RuleServiceGroup>,
        exportedPath: String?,
        staticNodeSnippet: String?,
        health: TunnelHealth
    ) -> String {
        let exe = resolvedExecutablePath
        let cmd = preferredCLICommand()
        let policy = policyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "PROXY"
            : policyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let formatArg = RuleGenerator.cliFormatArg(format)
        let serviceSlugs = services.map { group -> String in
            switch group {
            case .claude: return "claude"
            case .openai: return "openai"
            case .cursor: return "cursor"
            case .grok: return "grok"
            case .gemini: return "gemini"
            }
        }.sorted().joined(separator: ",")
        let activeServices = serviceSlugs.isEmpty ? "claude,openai,cursor" : serviceSlugs
        let guide = RuleGenerator.guide(for: format)

        var lines: [String] = [
            "请作为我的 macOS 网络配置助手，帮我把 AI NetGuard 生成的 \(format.rawValue) 规则安全导入到当前代理客户端（节点/策略名：`\(policy)`），确保所选 AI 流量稳定走该出口。",
            ""
        ]
        if let snippet = staticNodeSnippet?.trimmingCharacters(in: .whitespacesAndNewlines), !snippet.isEmpty {
            lines.append("【我准备的住宅 / ISP 节点配置（如需添加请先配置到客户端节点列表）】")
            lines.append("```")
            lines.append(snippet)
            lines.append("```")
            lines.append("")
        }
        lines.append("当前代理：\(health.detectedProxySource) (\(health.detectedProxyHost):\(health.detectedProxyPort))")
        lines.append("```bash")
        if !isCLIInstalled() {
            lines.append("\"\(exe)\" install-cli")
        }
        lines.append("\(cmd) rules --format \(formatArg) --services \(activeServices) --policy \"\(policy)\"")
        if let exportedPath, !exportedPath.isEmpty {
            lines.append("# 或直接读取已导出的规则文件: \(exportedPath)")
        }
        lines.append("\(cmd) audit")
        lines.append("```")
        lines.append("导入位置：\(guide.steps.first ?? "")")
        if format == .shadowrocket {
            lines.append("- **Shadowrocket 注意**：请作为「配置 → 模块」独立启用，切勿直接覆盖或改写用户当前主配置文件（`.conf`）。")
        }
        lines.append("完成后请帮我运行 `\(cmd) audit` 确认所有核心防护项已达标。")
        return lines.joined(separator: "\n")
    }

    static func auditFixPrompt(
        report: HealthAuditReport,
        health: TunnelHealth,
        settings: AppSettings
    ) -> String {
        let exe = resolvedExecutablePath
        let cmd = preferredCLICommand()
        let pendingItems = report.items.filter { !$0.passed || $0.points < $0.maxPoints }

        var lines: [String] = []
        lines.append("请作为我的 macOS 网络安全助手，使用 AI NetGuard CLI / MCP 帮我排查并修复以下防漏体检问题。")
        lines.append("")
        lines.append("当前状态：安全评分 \(report.score)/100，代理 \(health.detectedProxySource) (\(health.detectedProxyHost):\(health.detectedProxyPort)，\(health.proxyPortOpen ? "在线" : "离线"))。")

        if !isCLIInstalled() {
            lines.append("")
            lines.append("【第 1 步：安装 AI NetGuard CLI 与可选 MCP】")
            lines.append("```bash")
            lines.append("\"\(exe)\" install-cli")
            lines.append("# 如需为 Claude Code 接入 MCP Server：")
            lines.append(claudeMCPAddCommand())
            lines.append("```")
        }

        lines.append("")
        lines.append("【待处理体检项】")
        if pendingItems.isEmpty {
            lines.append("- 当前 6 项体检已全部满分通过，可运行 `\(cmd) status` 复核实时状态。")
        } else {
            for item in pendingItems {
                lines.append("- [\(item.points)/\(item.maxPoints)] \(item.title)：\(item.detail)")
                if let g = item.guidance {
                    lines.append("  建议操作：\(g)")
                }
            }
        }

        lines.append("")
        lines.append("【可执行命令】")
        lines.append("```bash")
        lines.append("# 1) 查看结构化体检详情")
        lines.append("\(cmd) audit --json")

        var suggestedCmds: [String] = []
        for item in pendingItems {
            switch item.id {
            case "proxy_port":
                suggestedCmds.append("\(cmd) fix proxy --auto  # 或 --host 127.0.0.1 --port <你的代理端口>")
            case "vpn_tun":
                if let proxyApp = RuleGenerator.preferredProxyApp(for: health) {
                    suggestedCmds.append("open \"\(proxyApp.path)\"  # 请在客户端内开启 TUN / 增强模式")
                } else {
                    suggestedCmds.append("# 请确认已启动代理客户端并开启 TUN / 增强模式")
                }
            case "no_leaks":
                if !settings.killSwitchEnabled {
                    suggestedCmds.append("\(cmd) fix kill-switch --on --action freeze")
                }
                suggestedCmds.append("\(cmd) status --json  # 核查直连泄漏进程并导出分流规则")
            case "exit_baseline":
                suggestedCmds.append("\(cmd) fix lock-exit  # 将当前纯净出口 IP/地区锁定为基准")
            case "cli_bound":
                suggestedCmds.append("\(cmd) fix claude-cli  # 死绑 ~/.claude/settings.json 本地代理")
            case "macos_firewall":
                suggestedCmds.append("open \"x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall\"  # 开启系统防火墙")
            case "dns_leak":
                if let proxyApp = RuleGenerator.preferredProxyApp(for: health) {
                    suggestedCmds.append("open \"\(proxyApp.path)\"  # 优先确认 AI 域名命中 DOMAIN-SUFFIX 代理且 IP-CIDR 带 no-resolve，并关闭浏览器安全 DNS；若切海外 DoH 请保留内网 [Host]/nameserver-policy")
                } else {
                    suggestedCmds.append("# 确保 AI 域名走 DOMAIN-SUFFIX 代理且 IP-CIDR 带 no-resolve，并关闭浏览器安全 DNS；若改用海外 DoH 请为内网保留本地分流")
                }
            case "timezone_match":
                suggestedCmds.append("open \"x-apple.systempreferences:com.apple.Date-Time-Settings.extension\"  # 调整系统时区与出口一致")
            default:
                break
            }
        }
        if suggestedCmds.isEmpty {
            suggestedCmds.append("\(cmd) fix all")
        }
        lines.append("# 2) 按需执行修复（或运行 `\(cmd) fix all` 一键应用安全推荐项）")
        lines.append(contentsOf: suggestedCmds)
        lines.append("# 3) 复检验证")
        lines.append("\(cmd) audit")
        lines.append("```")
        lines.append("说明：所有 `fix` 修改会写入 ~/Library/Application Support/AINetGuard/config.json，AI NetGuard 状态栏会在 3 秒内自动热加载生效。")

        return lines.joined(separator: "\n")
    }

    static func singleItemFixPrompt(item: HealthCheckItem, health: TunnelHealth) -> String {
        let exe = resolvedExecutablePath
        let cmd = preferredCLICommand()
        let fixCmd: String = {
            switch item.id {
            case "proxy_port": return "\(cmd) fix proxy --auto"
            case "vpn_tun": return "\(cmd) status --json"
            case "no_leaks": return "\(cmd) fix kill-switch --on --action freeze"
            case "exit_baseline": return "\(cmd) fix lock-exit"
            case "cli_bound": return "\(cmd) fix claude-cli"
            case "macos_firewall": return "open \"x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall\""
            case "dns_leak":
                if let proxyApp = RuleGenerator.preferredProxyApp(for: health) {
                    return "open \"\(proxyApp.path)\"  # 确认 AI 规则带 no-resolve 并关闭浏览器安全 DNS；若切海外 DoH 请保留内网分流"
                }
                return "\(cmd) rules --format clash  # 确保 AI 域名走代理规则且 IP-CIDR 带 no-resolve"
            case "timezone_match": return "open \"x-apple.systempreferences:com.apple.Date-Time-Settings.extension\""
            default: return "\(cmd) audit"
            }
        }()

        var lines: [String] = [
            "请帮我修复 AI NetGuard 安全体检未达标项：【\(item.title)】（当前得分 \(item.points)/\(item.maxPoints)）",
            "详情：\(item.detail)"
        ]
        if let guidance = item.guidance {
            lines.append("指引：\(guidance)")
        }
        lines.append("当前代理：\(health.detectedProxyHost):\(health.detectedProxyPort)")
        lines.append("```bash")
        if !isCLIInstalled() {
            lines.append("\"\(exe)\" install-cli")
        }
        lines.append(fixCmd)
        lines.append("\(cmd) audit")
        lines.append("```")
        return lines.joined(separator: "\n")
    }

    static func ruleApplyPrompt(
        format: RuleClientFormat,
        policyName: String,
        services: Set<RuleServiceGroup>,
        exportedPath: String?
    ) -> String {
        let exe = resolvedExecutablePath
        let cmd = preferredCLICommand()
        let policy = policyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "PROXY"
            : policyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let formatArg: String = {
            switch format {
            case .shadowrocket: return "shadowrocket"
            case .clash: return "clash"
            case .surge: return "surge"
            case .quantumultX: return "quantumultx"
            case .loon: return "loon"
            case .surfboard: return "surfboard"
            case .singBox: return "singbox"
            }
        }()
        let serviceSlugs = services.map { group -> String in
            switch group {
            case .claude: return "claude"
            case .openai: return "openai"
            case .cursor: return "cursor"
            case .grok: return "grok"
            case .gemini: return "gemini"
            }
        }.sorted().joined(separator: ",")

        let guide = RuleGenerator.guide(for: format)
        var lines: [String] = [
            "请帮我将 AI NetGuard 生成的 \(format.rawValue) 防漏规则应用到本机代理配置（策略/节点名：`\(policy)`）：",
            "",
            "```bash"
        ]
        if !isCLIInstalled() {
            lines.append("\"\(exe)\" install-cli")
        }
        let targetFile = exportedPath ?? "~/Downloads/ai-netguard-\(formatArg).\(format.fileExtension)"
        lines.append("\(cmd) rules --format \(formatArg) --policy \"\(policy)\" --services \(serviceSlugs) --include-apps --out \"\(targetFile)\"")
        lines.append(contentsOf: ["```", "", "客户端生效步骤："])
        for (idx, step) in guide.steps.enumerated() {
            lines.append("\(idx + 1). \(step)")
        }
        lines.append("完成后请运行 `\(cmd) audit` 验证是否已消除直连泄漏。")
        return lines.joined(separator: "\n")
    }

    static func customAppRoutePrompt(
        appName: String,
        bundlePath: String? = nil,
        policyName: String = "",
        countries: String = "",
        domains: [String] = [],
        port: Int = 0,
        health: TunnelHealth
    ) -> String {
        let exe = resolvedExecutablePath
        let cmd = preferredCLICommand()
        let cleanApp = appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "<应用名>" : appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPolicy = policyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCountries = countries.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let cleanDomains = domains.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let effectiveDomains = cleanDomains.isEmpty
            ? MonitoredAppConfig.suggestedRuleDomains(forAppName: cleanApp)
            : cleanDomains
        let detectedClient = RuleGenerator.detectedAnyProxyApp()
        let suggestedFormat = RuleGenerator.cliFormatArg(
            RuleGenerator.detectedClientFormat(proxySource: detectedClient?.name ?? health.detectedProxySource)
        )

        var routeCmd = "\(cmd) app route --app \"\(cleanApp)\""
        if let bundlePath, !bundlePath.isEmpty {
            routeCmd += " --bundle \"\(bundlePath)\""
        }
        routeCmd += " --policy \"\(cleanPolicy.isEmpty ? "<你的目标节点名>" : cleanPolicy)\""
        if !cleanCountries.isEmpty {
            routeCmd += " --countries \(cleanCountries)"
        }
        if !effectiveDomains.isEmpty {
            routeCmd += " --domains \"\(effectiveDomains.joined(separator: ","))\""
        }
        if port > 0 {
            routeCmd += " --port \(port)"
        }

        var lines: [String] = []
        lines.append("请作为我的 macOS 网络配置助手，帮我全自动把【\(cleanApp)】接入 AI NetGuard 并分流到\(cleanCountries.isEmpty ? "指定" : " \(cleanCountries) ")节点，尽量不要让我手动改配置：")
        lines.append("")
        lines.append("当前本机代理：\(detectedClient?.name ?? health.detectedProxySource)（\(health.detectedProxyHost):\(health.detectedProxyPort)，\(health.proxyPortOpen ? "在线" : "离线")）。")
        lines.append("")
        lines.append("【第 1 步：确认并实测节点真实地理（切勿只看节点名）】")
        if cleanPolicy.isEmpty {
            lines.append("- 我尚未填写具体节点名。请先运行 `\(cmd) nodes --probe --json`（或 MCP `list_proxy_nodes`）确认可用节点与真实出口国家（部分节点名标美区实际出口可能在日/港，必须以实测 `country`/`colo` 为准），再向我确认节点名。")
        } else {
            lines.append("- 目标节点/策略组名已指定为：`\(cleanPolicy)`（请务必在最后通过实测出口确认它真的落在期望国家）。")
        }
        lines.append("")
        lines.append("【第 2 步：一步写入 AI NetGuard 监控与分流规则（CLI 或 MCP `manage_app`）】")
        lines.append("```bash")
        if !isCLIInstalled() {
            lines.append("\"\(exe)\" install-cli")
        }
        lines.append("# 如果已接入 MCP，可直接调用 manage_app(action: \"route\", app: \"\(cleanApp)\", ...)")
        lines.append(routeCmd)
        lines.append("```")
        lines.append("")
        lines.append("【第 3 步：按客户端能力矩阵应用规则并强制实测验证】")
        lines.append("```bash")
        if suggestedFormat == "shadowrocket" {
            lines.append("\(cmd) rules --format shadowrocket --app \"\(cleanApp)\" | pbcopy")
        } else {
            lines.append("\(cmd) rules --format \(suggestedFormat) --include-apps")
        }
        lines.append("```")
        lines.append("- **config-file 客户端**（Clash Verge / FlClash / Mihomo / Surge / sing-box）：直接写入规则/覆写配置并重载；")
        lines.append("- **Shadowrocket（强制「单应用独立模块」，严禁改主 `.conf`）**：")
        lines.append("  1. **严禁直接修改、覆盖或替换用户当前启用的主配置文件（`.conf`，不论其文件名是什么）**，也**不要**运行 `\(cmd) shadowrocket add` 往主 `.conf` 里塞单应用规则（单应用分流写死进主配置会盖过模块且极难撤回）；")
        lines.append("  2. **严禁直接修改 iCloud 目录内 `.db` 文件**（会触发回滚或 0 字节截断），**不要用 `install?module=`**（不落地），**禁止生成 `FINAL,,PROXY`**（必须为 `FINAL,PROXY`）；")
        lines.append("  3. **必须使用单应用独立模块**：用 `\(cmd) rules --format shadowrocket --app \"\(cleanApp)\"` 生成带 `#!name=AI NetGuard · \(cleanApp)` 的纯文本模块并复制到剪贴板，引导用户在 Shadowrocket →「配置 → 模块」新建或覆盖同名模块（日后想恢复默认代理只需取消勾选 `✓` 即可 1 秒生效）；")
        lines.append("  4. 若模块启用/停用后实测仍走旧节点，**务必提醒用户检查当前启用的主 `.conf` 文件及其他已勾选的同名/重复模块中是否残留该应用域名旧规则**（主 `.conf` 命中优先级高于模块，需清理主 `.conf` 内残留的硬编码规则）；")
        lines.append("- **写完必须实测**：运行 `\(cmd) verify --app \"\(cleanApp)\"`（或 MCP `verify_route`）确认命中规则域名后的真实出口国家；若连续 2 次失败请立即停下来汇报，不要盲目重建整份配置（修改前均已自动备份，可随时 `\(cmd) fix undo` 还原）。")
        return lines.joined(separator: "\n")
    }
}
