package cli

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/audit"
	"github.com/Denszh/ai-net-guard/windows/internal/classifier"
	"github.com/Denszh/ai-net-guard/windows/internal/config"
	"github.com/Denszh/ai-net-guard/windows/internal/models"
	"github.com/Denszh/ai-net-guard/windows/internal/platform"
	"github.com/Denszh/ai-net-guard/windows/internal/probe"
	"github.com/Denszh/ai-net-guard/windows/internal/rules"
)

type ExecutionResult struct {
	ExitCode int
	Output   string
}

type AuditPayload struct {
	Settings    models.AppSettings
	Health      models.TunnelHealth
	Snapshots   []models.AppNetworkSnapshot
	ClaudeProbe *models.ExitProbeResult
	WebRTCProbe *models.WebRTCProbeResult
	Report      models.HealthAuditReport
}

type ClaudeSetupOutcome struct {
	ExitCode   int
	Text       string
	Markdown   string
	Structured map[string]any
}

func Run(args []string) int {
	platform.EnableVirtualTerminal()
	style := AutoStyle(args)
	if len(args) < 2 {
		fmt.Println(HelpText(style))
		return 0
	}

	cmd := args[1]
	subArgs := args[2:]

	switch cmd {
	case "--self-test":
		if RunSelfTests() {
			return 0
		}
		return 1
	case "--dump-snapshot":
		RunLiveSnapshotDump()
		return 0
	case "help", "-h", "--help":
		fmt.Println(HelpText(style))
		return 0
	case "version", "-v", "--version":
		fmt.Printf("AINetGuard %s (%s/%s)\n", models.AppVersion, runtime.GOOS, runtime.GOARCH)
		return 0
	case "install-cli":
		dir := ValueAfter("--dir", subArgs)
		msg, err := InstallCLI(dir)
		if err != nil {
			fmt.Fprintf(os.Stderr, "安装失败: %v\n", err)
			return 1
		}
		fmt.Println("  " + style.Green("✓ "+msg))
		return 0
	case "mcp-config":
		client := strings.ToLower(ValueAfter("--client", subArgs))
		if client == "claude" {
			fmt.Println(ClaudeMCPAddCommand())
		} else {
			fmt.Println(MCPJSONSnippet())
		}
		return 0
	case "mcp":
		if len(subArgs) == 0 {
			return 0 // handled by main
		}
		switch subArgs[0] {
		case "config":
			client := strings.ToLower(ValueAfter("--client", subArgs[1:]))
			if client == "claude" {
				fmt.Println(ClaudeMCPAddCommand())
			} else {
				fmt.Println(MCPJSONSnippet())
			}
			return 0
		case "install":
			res := RunMCPInstallCommand(subArgs[1:], style)
			fmt.Println(res.Output)
			return res.ExitCode
		default:
			fmt.Fprintf(os.Stderr, "未知 mcp 子命令: %s\n", subArgs[0])
			return 1
		}
	case "status":
		asJSON := HasFlag("--json", subArgs)
		noProbe := HasFlag("--no-probe", subArgs)
		fmt.Println(StatusOutput(asJSON, !noProbe, style))
		return 0
	case "audit":
		if HasFlag("--fix", subArgs) {
			res := RunInteractiveAuditFix(subArgs, style)
			if res.Output != "" {
				fmt.Println(res.Output)
			}
			return res.ExitCode
		}
		asJSON := HasFlag("--json", subArgs)
		noProbe := HasFlag("--no-probe", subArgs)
		out, passedAll := AuditOutput(asJSON, !noProbe, style)
		fmt.Println(out)
		if passedAll {
			return 0
		}
		return 2
	case "fix":
		res := RunFixCommand(subArgs, style)
		fmt.Println(res.Output)
		return res.ExitCode
	case "setup":
		res := RunSetupCommand(subArgs, style)
		fmt.Println(res.Output)
		return res.ExitCode
	case "rules":
		res := RunRulesCommand(subArgs, style)
		fmt.Println(res.Output)
		return res.ExitCode
	case "dry-run":
		res := DryRunOutput(HasFlag("--json", subArgs), style)
		fmt.Println(res.Output)
		return res.ExitCode
	default:
		fmt.Fprintf(os.Stderr, "未知命令: %s\n", cmd)
		fmt.Println(HelpText(style))
		return 1
	}
}

func CollectAuditPayload(probeExit bool, cachedProbe *models.ExitProbeResult) AuditPayload {
	settings := config.Load()
	health := platformHealth(settings)
	procs := platform.CollectProcesses()
	pidToAppID, pidToName := platform.BuildProcessMap(procs, settings.MonitoredApps)

	customProxyByApp := map[string]struct {
		Host string
		Port int
	}{}
	for _, app := range settings.MonitoredApps {
		if app.Enabled && app.HasCustomProxy() {
			h, p := app.ResolvedProxy(health.DetectedProxyHost, health.DetectedProxyPort)
			customProxyByApp[app.ID] = struct {
				Host string
				Port int
			}{Host: h, Port: p}
		}
	}

	connsByApp := probe.CollectConnections(pidToAppID, pidToName, health.DetectedProxyHost, health.DetectedProxyPort, health, customProxyByApp)

	pidsByApp := map[string][]int32{}
	for pid, appID := range pidToAppID {
		pidsByApp[appID] = append(pidsByApp[appID], pid)
	}

	claudeProbe := cachedProbe
	probesByKey := map[string]models.ExitProbeResult{}
	if probeExit && health.ProxyPortOpen {
		claudeURL := "https://claude.ai/cdn-cgi/trace"
		cProbe := probe.ProbeExitIP("Claude", claudeURL, health.DetectedProxyHost, health.DetectedProxyPort, settings.ExpectedExitIP, settings.ExpectedExitCountry)
		claudeProbe = &cProbe
		probesByKey[fmt.Sprintf("%s:%d|%s", health.DetectedProxyHost, health.DetectedProxyPort, claudeURL)] = cProbe

		for _, cfg := range settings.MonitoredApps {
			if !cfg.Enabled {
				continue
			}
			trimmed := strings.TrimSpace(cfg.ProbeURL)
			hasCustomProbe := trimmed != "" && trimmed != "https://1.1.1.1/cdn-cgi/trace"
			if !(cfg.HasGeoFenceRule() || cfg.FreezeOnExitIPChange || cfg.HasCustomProxy() || cfg.CustomPolicyName != "" || hasCustomProbe) {
				continue
			}
			rawURL := trimmed
			if rawURL == "" {
				rawURL = "https://1.1.1.1/cdn-cgi/trace"
			}
			if !strings.Contains(rawURL, "://") {
				rawURL = "https://" + rawURL
			}
			h, p := cfg.ResolvedProxy(health.DetectedProxyHost, health.DetectedProxyPort)
			k := fmt.Sprintf("%s:%d|%s", h, p, rawURL)
			if _, ok := probesByKey[k]; !ok {
				probesByKey[k] = probe.ProbeExitIP(cfg.Name, rawURL, h, p, "", "")
			}
		}
	}

	var snapshots []models.AppNetworkSnapshot
	var activeWebRTCApps []string
	for _, cfg := range settings.MonitoredApps {
		if !cfg.Enabled {
			continue
		}
		pids := pidsByApp[cfg.ID]
		allRecords := connsByApp[cfg.ID]
		var nonIPC, ipc []models.ConnectionRecord
		for _, r := range allRecords {
			if r.RouteKind == models.RouteLocalIPC {
				ipc = append(ipc, r)
			} else {
				nonIPC = append(nonIPC, r)
			}
		}
		rb := models.SummarizeAppRoutes(cfg, health.ProxyPortOpen, nonIPC)
		hasDirectLeak := rb.HasDirectLeak
		hasWebRTC := rb.HasWebRTCLeak
		hasTunWarn := rb.HasTunOnly
		hasPartialTun := rb.HasPartialTun
		var primaryRoute models.RouteKind
		bestRank := -1
		cands := nonIPC
		if len(cands) == 0 {
			cands = ipc
		}
		for _, c := range cands {
			if c.RouteKind.PriorityRank() > bestRank {
				bestRank = c.RouteKind.PriorityRank()
				primaryRoute = c.RouteKind
			}
		}
		if hasWebRTC {
			activeWebRTCApps = append(activeWebRTCApps, cfg.Name)
		}

		rawProbeURL := strings.TrimSpace(cfg.ProbeURL)
		if rawProbeURL == "" {
			rawProbeURL = "https://1.1.1.1/cdn-cgi/trace"
		}
		if !strings.Contains(rawProbeURL, "://") {
			rawProbeURL = "https://" + rawProbeURL
		}
		h, p := cfg.ResolvedProxy(health.DetectedProxyHost, health.DetectedProxyPort)
		var appProbe *models.ExitProbeResult
		if pr, ok := probesByKey[fmt.Sprintf("%s:%d|%s", h, p, rawProbeURL)]; ok {
			cp := pr
			appProbe = &cp
		} else if !cfg.HasCustomProxy() && claudeProbe != nil {
			cp := *claudeProbe
			appProbe = &cp
		}

		var geoViol, ipDrift string
		if appProbe != nil {
			if cfg.HasGeoFenceRule() {
				geoViol = classifier.EvaluateGeoFence(cfg.ExpectedCountries, cfg.ExpectedIPPrefix, appProbe.IP, appProbe.Country)
			}
			if cfg.FreezeOnExitIPChange {
				expIP := settings.ExpectedExitIP
				if cfg.HasCustomProxy() {
					expIP = ""
				}
				ipDrift = classifier.EvaluateExitIPDrift(expIP, "", appProbe.IP, appProbe.Country, cfg.FreezeOnExitIPChange)
			}
		}

		snapshots = append(snapshots, models.AppNetworkSnapshot{
			Config:               cfg,
			IsRunning:            len(pids) > 0,
			PIDs:                 pids,
			Connections:          nonIPC,
			LocalIPCConnections:  ipc,
			PrimaryRoute:            primaryRoute,
			HasDirectLeak:           hasDirectLeak,
			HasWebRTCLeak:           hasWebRTC,
			HasTunnelOnlyWarning:    hasTunWarn,
			HasPartialTunnelWarning: hasPartialTun,
			ExplicitProxyCount:      rb.ExplicitCount,
			TunConnectionsCount:     rb.TunCount,
			ExplicitProxyProcesses:  rb.ExplicitProcs,
			TunProcesses:            rb.TunProcs,
			DirectLeakProcesses:     rb.LeakProcs,
			AppExitProbe:            appProbe,
			GeoViolationMessage:  geoViol,
			ExitIPDriftMessage:   ipDrift,
		})
	}

	var webrtcProbe *models.WebRTCProbeResult
	var dnsProbe *models.DNSLeakProbeResult
	var exitQuality *models.ExitIPQuality
	if probeExit {
		knownIPs := map[string]bool{}
		if claudeProbe != nil && claudeProbe.IP != "" {
			knownIPs[claudeProbe.IP] = true
		}
		for _, p := range probesByKey {
			if p.IP != "" {
				knownIPs[p.IP] = true
			}
		}
		wp := probe.ProbeWebRTCLeak(knownIPs, activeWebRTCApps)
		webrtcProbe = &wp
		if health.ProxyPortOpen || health.ShadowrocketTunnelUp {
			pHost, pPort := health.DetectedProxyHost, health.DetectedProxyPort
			if !health.ProxyPortOpen {
				pHost, pPort = "", 0
			}
			cHint := ""
			if claudeProbe != nil {
				cHint = claudeProbe.Country
			}
			dp := probe.ProbeDNSLeak(pHost, pPort, cHint)
			dnsProbe = &dp
			exitQuality = probe.ProbeExitIPQuality(pHost, pPort)
		}
	}

	rep := audit.RunAuditWithExtras(settings, health, snapshots, claudeProbe, webrtcProbe, audit.AuditExtras{
		DNSLeak:     dnsProbe,
		ExitQuality: exitQuality,
	})
	return AuditPayload{
		Settings:    settings,
		Health:      health,
		Snapshots:   snapshots,
		ClaudeProbe: claudeProbe,
		WebRTCProbe: webrtcProbe,
		Report:      rep,
	}
}

func platformHealth(settings models.AppSettings) models.TunnelHealth {
	return probe.CollectTunnelHealth(settings)
}

func StatusMap(p AuditPayload) map[string]any {
	exitMap := map[string]any{}
	if p.ClaudeProbe != nil {
		exitMap["ip"] = p.ClaudeProbe.IP
		exitMap["country"] = p.ClaudeProbe.Country
		exitMap["colo"] = p.ClaudeProbe.Colo
		exitMap["latencyMs"] = p.ClaudeProbe.LatencyMs
		exitMap["error"] = p.ClaudeProbe.Error
		exitMap["matchesExpected"] = p.ClaudeProbe.MatchesExpected
	}
	apps := make([]map[string]any, 0, len(p.Snapshots))
	for _, s := range p.Snapshots {
		route := "idle"
		if s.PrimaryRoute != "" {
			route = string(s.PrimaryRoute)
		} else if !s.IsRunning {
			route = "stopped"
		}
		h, port := s.Config.ResolvedProxy(p.Health.DetectedProxyHost, p.Health.DetectedProxyPort)
		var appExit any
		if s.AppExitProbe != nil {
			appExit = map[string]any{
				"ip":        s.AppExitProbe.IP,
				"country":   s.AppExitProbe.Country,
				"colo":      s.AppExitProbe.Colo,
				"latencyMs": s.AppExitProbe.LatencyMs,
			}
		}
		apps = append(apps, map[string]any{
			"id":                      s.Config.ID,
			"name":                    s.Config.Name,
			"running":                 s.IsRunning,
			"pids":                    s.PIDs,
			"primaryRoute":            route,
			"connectionCount":         len(s.Connections),
			"hasDirectLeak":           s.HasDirectLeak,
			"hasWebRTCLeak":           s.HasWebRTCLeak,
			"hasTunnelOnlyWarning":    s.HasTunnelOnlyWarning,
			"hasPartialTunnelWarning": s.HasPartialTunnelWarning,
			"explicitProxyCount":      s.ExplicitProxyCount,
			"tunConnectionsCount":     s.TunConnectionsCount,
			"explicitProxyProcesses":  s.ExplicitProxyProcesses,
			"tunProcesses":            s.TunProcesses,
			"directLeakProcesses":     s.DirectLeakProcesses,
			"geoViolation":            s.GeoViolationMessage,
			"exitIPDrift":             s.ExitIPDriftMessage,
			"expectedCountry":         s.Config.ExpectedCountries,
			"freezeOnIPChange":        s.Config.FreezeOnExitIPChange,
			"resolvedProxy":           fmt.Sprintf("%s:%d", h, port),
			"customPolicy":            s.Config.CustomPolicyName,
			"exitProbe":               appExit,
		})
	}
	return map[string]any{
		"version":     models.AppVersion,
		"platform":    runtime.GOOS,
		"generatedAt": time.Now().Format(time.RFC3339),
		"proxy": map[string]any{
			"host":     p.Health.DetectedProxyHost,
			"port":     p.Health.DetectedProxyPort,
			"portOpen": p.Health.ProxyPortOpen,
			"source":   p.Health.DetectedProxySource,
			"appName":  p.Health.DetectedProxyAppName,
		},
		"tunnels":             p.Health.ActiveTunnels,
		"claudeSettingsBound": p.Health.ClaudeSettingsBound,
		"killSwitchEnabled":   p.Settings.KillSwitchEnabled,
		"killSwitchAction":    p.Settings.KillSwitchAction,
		"expectedExitIP":      p.Settings.ExpectedExitIP,
		"expectedExitCountry": p.Settings.ExpectedExitCountry,
		"exitProbe":           exitMap,
		"webRTCProbe":         p.WebRTCProbe,
		"apps":                apps,
	}
}

func StatusJSON(p AuditPayload) string {
	return PrettyJSON(StatusMap(p))
}

func StatusOutput(asJSON, probeExit bool, style TerminalStyle) string {
	p := CollectAuditPayload(probeExit, nil)
	if asJSON {
		return StatusJSON(p)
	}
	proxyBadge := style.Red("离线")
	if p.Health.ProxyPortOpen {
		proxyBadge = style.Green("在线")
	}
	exitText := "未探测"
	if p.ClaudeProbe != nil && p.ClaudeProbe.IP != "" {
		lat := ""
		if p.ClaudeProbe.LatencyMs != nil {
			lat = fmt.Sprintf(" %dms", *p.ClaudeProbe.LatencyMs)
		}
		exitText = fmt.Sprintf("%s %s (%s%s)", models.CountryFlagEmoji(p.ClaudeProbe.Country), p.ClaudeProbe.IP, p.ClaudeProbe.Country, lat)
	}
	ksText := style.Amber("关闭")
	if p.Settings.KillSwitchEnabled {
		ksText = style.Green("开启 (" + p.Settings.KillSwitchAction.ShortLabel() + ")")
	}
	cliText := style.Amber("未绑定")
	if p.Health.ClaudeSettingsBound {
		cliText = style.Green("已死绑")
	}
	tuns := "无"
	if len(p.Health.ActiveTunnels) > 0 {
		var parts []string
		for _, t := range p.Health.ActiveTunnels {
			parts = append(parts, fmt.Sprintf("%s:%s", t.Label, t.Interface))
		}
		tuns = strings.Join(parts, ", ")
	}
	card := RenderCard(
		"AI NetGuard 网络状态",
		proxyBadge,
		[]string{
			fmt.Sprintf("%s  %s (%s:%d)", style.Dim("代理通道:"), p.Health.DetectedProxySource, p.Health.DetectedProxyHost, p.Health.DetectedProxyPort),
			fmt.Sprintf("%s  %s", style.Dim("虚拟隧道:"), tuns),
			fmt.Sprintf("%s  %s", style.Dim("出口探测:"), exitText),
			fmt.Sprintf("%s  Kill Switch %s · Claude CLI %s", style.Dim("安全防线:"), ksText, cliText),
		},
		style.CardWidth,
		ToneBrand,
		style,
	)

	var rows [][]string
	for _, s := range p.Snapshots {
		route := style.Muted("未运行")
		if s.PrimaryRoute != "" {
			lbl := s.PrimaryRoute.ShortLabel()
			switch s.PrimaryRoute {
			case models.RouteDirectLeak:
				route = style.BoldRed(lbl)
			case models.RouteProxyLock:
				route = style.Green(lbl)
			default:
				route = style.Brand(lbl)
			}
		} else if s.IsRunning {
			route = style.Dim("运行中(空闲)")
		}
		leak := style.Green("安全")
		if s.HasDirectLeak || s.HasWebRTCLeak || s.GeoViolationMessage != "" || s.ExitIPDriftMessage != "" {
			leak = style.BoldRed("异常!")
		}
		rows = append(rows, []string{
			s.Config.Name,
			strconv.Itoa(len(s.PIDs)),
			route,
			strconv.Itoa(len(s.Connections)),
			leak,
		})
	}
	tbl := RenderTable([]TableColumn{{"应用"}, {"PID数"}, {"主路由"}, {"连接"}, {"状态"}}, rows, style)
	return card + "\n\n" + tbl
}

func AuditMap(p AuditPayload) map[string]any {
	letter, label := GradeFor(p.Report.Score)
	items := make([]map[string]any, 0, len(p.Report.Items))
	for _, it := range p.Report.Items {
		items = append(items, map[string]any{
			"id":         it.ID,
			"title":      it.Title,
			"detail":     it.Detail,
			"guidance":   it.Guidance,
			"points":     it.Points,
			"maxPoints":  it.MaxPoints,
			"passed":     it.Passed,
			"isAdvisory": it.IsAdvisory,
			"fixCmd":     SuggestedFixCommand(it),
		})
	}
	return map[string]any{
		"score":     p.Report.Score,
		"grade":     letter,
		"label":     label,
		"auditedAt": p.Report.AuditedAt.Format(time.RFC3339),
		"items":     items,
	}
}

func AuditJSON(p AuditPayload) string {
	return PrettyJSON(AuditMap(p))
}

func AuditOutput(asJSON, probeExit bool, style TerminalStyle) (string, bool) {
	p := CollectAuditPayload(probeExit, nil)
	if asJSON {
		allPass := true
		for _, it := range p.Report.Items {
			if !it.IsAdvisory && !it.Passed {
				allPass = false
				break
			}
		}
		return AuditJSON(p), allPass
	}

	letter, label := GradeFor(p.Report.Score)
	tone := ToneGreen
	if p.Report.Score < 70 {
		tone = ToneRed
	} else if p.Report.Score < 95 {
		tone = ToneAmber
	}
	var lines []string
	allPassed := true
	for _, it := range p.Report.Items {
		if !it.IsAdvisory && !it.Passed {
			allPassed = false
		}
		mark := style.Green("✓")
		if !it.Passed {
			if it.IsAdvisory {
				mark = style.Amber("▲")
			} else {
				mark = style.Red("✖")
			}
		} else if it.Points < it.MaxPoints {
			mark = style.Amber("▲")
		}
		badge := fmt.Sprintf("(%d/%d)", it.Points, it.MaxPoints)
		if it.IsAdvisory {
			if it.Passed {
				badge = "(环境建议 · 正常)"
			} else {
				badge = "(环境建议)"
			}
		}
		lines = append(lines, fmt.Sprintf("%s %s %s — %s", mark, style.Bold(it.Title), badge, it.Detail))
		if (!it.Passed || it.Points < it.MaxPoints) && it.Guidance != "" {
			lines = append(lines, "   "+style.Dim(it.Guidance))
		}
		if cmd := SuggestedFixCommand(it); cmd != "" && (!it.Passed || it.Points < it.MaxPoints) {
			lines = append(lines, "   "+style.Brand("→ 执行: "+cmd))
		}
	}
	card := RenderCard(
		fmt.Sprintf("AI NetGuard 安全体检 — %d/100", p.Report.Score),
		style.Bold(fmt.Sprintf("Grade %s (%s)", letter, label)),
		lines,
		style.CardWidth,
		tone,
		style,
	)
	return card, allPassed
}

func SuggestedFixCommand(item models.HealthCheckItem) string {
	switch item.ID {
	case "proxy_port":
		return "ai-netguard fix proxy --auto"
	case "no_leaks":
		if item.FixAction == models.FixEnableKillSwitch {
			return "ai-netguard fix kill-switch --on --action freeze"
		}
		return "ai-netguard status"
	case "exit_baseline":
		return "ai-netguard fix lock-exit"
	case "cli_bound":
		return "ai-netguard fix claude-cli"
	case "windows_firewall":
		return "start windowsdefender://network"
	default:
		return ""
	}
}

func RunInteractiveAuditFix(args []string, style TerminalStyle) ExecutionResult {
	noProbe := HasFlag("--no-probe", args)
	dryRun := HasFlag("--dry-run", args)
	autoYes := HasFlag("--yes", args) || HasFlag("-y", args)

	payload := CollectAuditPayload(!noProbe, nil)
	type planItem struct {
		title string
		args  []string
		path  string
	}
	var plans []planItem
	if !payload.Settings.KillSwitchEnabled {
		plans = append(plans, planItem{
			title: "开启断网防泄漏保护 (冻结进程 + 出口 IP 漂移联动)",
			args:  []string{"kill-switch", "--on", "--action", "freeze", "--ip-drift-on"},
			path:  config.ShortenHome(config.ConfigURL()),
		})
	}
	if !payload.Health.ClaudeSettingsBound {
		plans = append(plans, planItem{
			title: fmt.Sprintf("死绑 Claude Code CLI 代理至 %s:%d", payload.Health.DetectedProxyHost, payload.Health.DetectedProxyPort),
			args:  []string{"claude-cli"},
			path:  "~/.claude/settings.json",
		})
	}
	if !payload.Health.ProxyPortOpen && !payload.Settings.AutoDetectProxy {
		plans = append(plans, planItem{
			title: "开启本地代理自动识别",
			args:  []string{"proxy", "--auto"},
			path:  config.ShortenHome(config.ConfigURL()),
		})
	}
	if payload.Settings.ExpectedExitIP == "" && payload.ClaudeProbe != nil && payload.ClaudeProbe.IP != "" {
		plans = append(plans, planItem{
			title: fmt.Sprintf("锁定当前出口 IP 为基准: %s (%s)", payload.ClaudeProbe.IP, payload.ClaudeProbe.Country),
			args:  []string{"lock-exit"},
			path:  config.ShortenHome(config.ConfigURL()),
		})
	}

	if len(plans) == 0 {
		msg := RenderCard("无需自动修复", style.Green("已就绪 ✓"), []string{
			fmt.Sprintf("当前可自动修复的防漏项均已开启（当前评分: %d/100）。", payload.Report.Score),
		}, style.CardWidth, ToneGreen, style)
		return ExecutionResult{ExitCode: 0, Output: msg}
	}

	if dryRun {
		var lines []string
		for i, p := range plans {
			lines = append(lines, fmt.Sprintf("[%d] %s (%s)", i+1, p.title, p.path))
		}
		return ExecutionResult{
			ExitCode: 0,
			Output:   RenderCard("安全修复预览 (Dry-Run 未写入)", style.Amber(fmt.Sprintf("%d 项", len(plans))), lines, style.CardWidth, ToneBrand, style),
		}
	}

	if !autoYes {
		if !IsStdinTTY() {
			return ExecutionResult{ExitCode: 1, Output: "非交互终端下请附加 --yes 自动确认，或附加 --dry-run 仅预览。"}
		}
		fmt.Printf("\n  发现 %d 项可自动修复，是否全部应用？ [y/N]: ", len(plans))
		reader := bufio.NewReader(os.Stdin)
		ans, _ := reader.ReadString('\n')
		ans = strings.ToLower(strings.TrimSpace(ans))
		if ans != "y" && ans != "yes" && ans != "a" {
			return ExecutionResult{ExitCode: 0, Output: "  已取消，未修改任何配置。"}
		}
	}

	var out []string
	hadErr := false
	for _, p := range plans {
		r := RunFixCommand(p.args, style)
		if r.ExitCode == 0 {
			out = append(out, "  "+style.Green("✓")+" "+r.Output)
		} else {
			hadErr = true
			out = append(out, "  "+style.Red("✖")+" "+r.Output)
		}
	}
	code := 0
	if hadErr {
		code = 1
	}
	return ExecutionResult{ExitCode: code, Output: strings.Join(out, "\n")}
}

func RunFixCommand(args []string, style TerminalStyle) ExecutionResult {
	if len(args) == 0 {
		return ExecutionResult{ExitCode: 1, Output: "缺少修复子命令。可选: kill-switch | ip-lock | app-proxy | claude-cli | lock-exit | proxy | geo | all | undo"}
	}
	target := args[0]
	rest := args[1:]

	if target == "undo" {
		if HasFlag("--list", rest) {
			recs := config.ListBackups("")
			if len(recs) == 0 {
				return ExecutionResult{ExitCode: 0, Output: "暂无配置备份记录。"}
			}
			var rows [][]string
			for i, rec := range recs {
				if i >= 10 {
					break
				}
				var files []string
				for _, f := range rec.Files {
					files = append(files, config.ShortenHome(f.OriginalPath))
				}
				rows = append(rows, []string{
					rec.CreatedAt.Format("2006-01-02 15:04:05"),
					rec.Reason,
					strings.Join(files, ", "),
				})
			}
			return ExecutionResult{ExitCode: 0, Output: RenderTable([]TableColumn{{"时间"}, {"变更说明"}, {"涉及文件"}}, rows, style)}
		}
		msg, err := config.UndoLast("")
		if err != nil {
			return ExecutionResult{ExitCode: 1, Output: err.Error()}
		}
		return ExecutionResult{ExitCode: 0, Output: msg}
	}

	settings := config.Load()
	health := platformHealth(settings)

	switch target {
	case "kill-switch":
		_, _ = config.Snapshot("fix kill-switch", []string{config.ConfigURL()}, "")
		if HasFlag("--off", rest) {
			settings.KillSwitchEnabled = false
		} else if HasFlag("--on", rest) || (!HasFlag("--ip-drift-on", rest) && !HasFlag("--ip-drift-off", rest)) {
			settings.KillSwitchEnabled = true
		}
		if HasFlag("--ip-drift-on", rest) {
			settings.KillSwitchOnExitIPDrift = true
		} else if HasFlag("--ip-drift-off", rest) {
			settings.KillSwitchOnExitIPDrift = false
		}
		if act := ValueAfter("--action", rest); act != "" {
			switch strings.ToLower(act) {
			case "freeze", "sigstop", "suspend":
				settings.KillSwitchAction = models.KillSwitchFreeze
			case "terminate", "sigterm", "kill":
				settings.KillSwitchAction = models.KillSwitchTerminate
			case "alert", "alertonly":
				settings.KillSwitchAction = models.KillSwitchAlertOnly
			default:
				return ExecutionResult{ExitCode: 1, Output: fmt.Sprintf("未知 action: %s（支持 freeze | terminate | alert）", act)}
			}
		}
		_ = config.Save(settings)
		stateTxt := "关闭"
		if settings.KillSwitchEnabled {
			stateTxt = "开启"
		}
		driftTxt := "关闭"
		if settings.KillSwitchOnExitIPDrift {
			driftTxt = "开启"
		}
		return ExecutionResult{
			ExitCode: 0,
			Output:   fmt.Sprintf("已更新断网保护: %s（策略: %s，IP漂移联动: %s）", stateTxt, settings.KillSwitchAction.ShortLabel(), driftTxt),
		}

	case "claude-cli":
		unbind := HasFlag("--unbind", rest)
		reason := "bind claude-cli"
		if unbind {
			reason = "unbind claude-cli"
		}
		_, _ = config.Snapshot(reason, []string{config.ClaudeSettingsPath()}, "")
		host := ValueAfter("--host", rest)
		if host == "" {
			host = health.DetectedProxyHost
		}
		port := health.DetectedProxyPort
		if pStr := ValueAfter("--port", rest); pStr != "" {
			if p, err := strconv.Atoi(pStr); err == nil && p > 0 {
				port = p
			}
		}
		msg, err := config.ToggleClaudeCLIProxyLock(!unbind, host, port)
		if err != nil {
			return ExecutionResult{ExitCode: 1, Output: "操作失败: " + err.Error()}
		}
		return ExecutionResult{ExitCode: 0, Output: msg}

	case "lock-exit":
		if !health.ProxyPortOpen {
			return ExecutionResult{ExitCode: 1, Output: fmt.Sprintf("当前代理端口 %s:%d 未在线，无法探测并锁定出口 IP", health.DetectedProxyHost, health.DetectedProxyPort)}
		}
		p := probe.ProbeExitIP("Claude", "https://claude.ai/cdn-cgi/trace", health.DetectedProxyHost, health.DetectedProxyPort, "", "")
		if p.IP == "" {
			return ExecutionResult{ExitCode: 1, Output: "出口探测失败: " + p.Error}
		}
		_, _ = config.Snapshot("lock-exit", []string{config.ConfigURL()}, "")
		settings.ExpectedExitIP = p.IP
		settings.ExpectedExitCountry = p.Country
		_ = config.Save(settings)
		return ExecutionResult{ExitCode: 0, Output: fmt.Sprintf("已锁定基准出口: %s (%s)", p.IP, p.Country)}

	case "proxy":
		if HasFlag("--auto", rest) {
			_, _ = config.Snapshot("fix proxy --auto", []string{config.ConfigURL()}, "")
			settings.AutoDetectProxy = true
			_ = config.Save(settings)
			return ExecutionResult{ExitCode: 0, Output: "已启用自动识别系统/本地代理端口"}
		}
		host := ValueAfter("--host", rest)
		pStr := ValueAfter("--port", rest)
		p, err := strconv.Atoi(pStr)
		if host == "" || err != nil || p <= 0 {
			return ExecutionResult{ExitCode: 1, Output: "用法: ai-netguard fix proxy --auto 或 --host 127.0.0.1 --port 7897"}
		}
		_, _ = config.Snapshot(fmt.Sprintf("fix proxy %s:%d", host, p), []string{config.ConfigURL()}, "")
		settings.AutoDetectProxy = false
		settings.ProxyHost = host
		settings.ProxyPort = p
		_ = config.Save(settings)
		return ExecutionResult{ExitCode: 0, Output: fmt.Sprintf("已固定代理为 %s:%d", host, p)}

	case "geo":
		appID := ValueAfter("--app", rest)
		idx := findAppIndex(settings.MonitoredApps, appID)
		if idx < 0 {
			return ExecutionResult{ExitCode: 1, Output: "未找到应用。可选 --app: " + appIDList(settings.MonitoredApps)}
		}
		_, _ = config.Snapshot("fix geo "+appID, []string{config.ConfigURL()}, "")
		if c := ValueAfter("--countries", rest); c != "" {
			settings.MonitoredApps[idx].ExpectedCountries = strings.ToUpper(c)
		}
		if p := ValueAfter("--ip-prefix", rest); p != "" {
			settings.MonitoredApps[idx].ExpectedIPPrefix = p
		}
		_ = config.Save(settings)
		app := settings.MonitoredApps[idx]
		return ExecutionResult{ExitCode: 0, Output: fmt.Sprintf("已更新 %s 地理围栏: countries='%s', ipPrefix='%s'", app.Name, app.ExpectedCountries, app.ExpectedIPPrefix)}

	case "ip-lock":
		appID := ValueAfter("--app", rest)
		idx := findAppIndex(settings.MonitoredApps, appID)
		if idx < 0 {
			return ExecutionResult{ExitCode: 1, Output: "未找到应用。可选 --app: " + appIDList(settings.MonitoredApps)}
		}
		_, _ = config.Snapshot("fix ip-lock "+appID, []string{config.ConfigURL()}, "")
		enabled := !HasFlag("--off", rest)
		settings.MonitoredApps[idx].FreezeOnExitIPChange = enabled
		if enabled {
			settings.MonitoredApps[idx].ProtectWithKillSwitch = true
			settings.KillSwitchOnExitIPDrift = true
		}
		_ = config.Save(settings)
		txt := "关闭"
		if enabled {
			txt = "开启"
		}
		return ExecutionResult{ExitCode: 0, Output: fmt.Sprintf("已%s %s 出口 IP 变动断网锁", txt, settings.MonitoredApps[idx].Name)}

	case "app-proxy":
		appID := ValueAfter("--app", rest)
		idx := findAppIndex(settings.MonitoredApps, appID)
		if idx < 0 {
			return ExecutionResult{ExitCode: 1, Output: "未找到应用。可选 --app: " + appIDList(settings.MonitoredApps)}
		}
		_, _ = config.Snapshot("fix app-proxy "+appID, []string{config.ConfigURL()}, "")
		if HasFlag("--clear", rest) {
			settings.MonitoredApps[idx].CustomProxyHost = ""
			settings.MonitoredApps[idx].CustomProxyPort = 0
			if pol := ValueAfter("--policy", rest); pol != "" {
				settings.MonitoredApps[idx].CustomPolicyName = pol
			}
			_ = config.Save(settings)
			return ExecutionResult{ExitCode: 0, Output: fmt.Sprintf("已恢复 %s 跟随全局代理", settings.MonitoredApps[idx].Name)}
		}
		host := ValueAfter("--host", rest)
		if host == "" {
			host = "127.0.0.1"
		}
		p, err := strconv.Atoi(ValueAfter("--port", rest))
		if err != nil || p <= 0 {
			return ExecutionResult{ExitCode: 1, Output: "用法: ai-netguard fix app-proxy --app <id> --host 127.0.0.1 --port 7891 或 --clear"}
		}
		settings.MonitoredApps[idx].CustomProxyHost = host
		settings.MonitoredApps[idx].CustomProxyPort = p
		if pol := ValueAfter("--policy", rest); pol != "" {
			settings.MonitoredApps[idx].CustomPolicyName = pol
		}
		_ = config.Save(settings)
		return ExecutionResult{ExitCode: 0, Output: fmt.Sprintf("已为 %s 设置独立代理 %s:%d", settings.MonitoredApps[idx].Name, host, p)}

	case "all":
		_, _ = config.Snapshot("fix all", []string{config.ConfigURL(), config.ClaudeSettingsPath()}, "")
		var logs []string
		if !settings.KillSwitchEnabled {
			settings.KillSwitchEnabled = true
			settings.KillSwitchAction = models.KillSwitchFreeze
			logs = append(logs, "• 已开启断网保护 (冻结防漏)")
		}
		if !health.ClaudeSettingsBound {
			if msg, err := config.ToggleClaudeCLIProxyLock(true, health.DetectedProxyHost, health.DetectedProxyPort); err == nil {
				logs = append(logs, "• "+msg)
			} else {
				logs = append(logs, "• CLI 绑定失败: "+err.Error())
			}
		}
		if health.ProxyPortOpen && settings.ExpectedExitIP == "" {
			p := probe.ProbeExitIP("Claude", "https://claude.ai/cdn-cgi/trace", health.DetectedProxyHost, health.DetectedProxyPort, "", "")
			if p.IP != "" {
				settings.ExpectedExitIP = p.IP
				settings.ExpectedExitCountry = p.Country
				logs = append(logs, fmt.Sprintf("• 已锁定基准出口 IP: %s (%s)", p.IP, p.Country))
			}
		}
		_ = config.Save(settings)
		refreshed := CollectAuditPayload(health.ProxyPortOpen, nil).Report
		logs = append(logs, fmt.Sprintf("• 当前体检总分: %d/100", refreshed.Score))
		return ExecutionResult{ExitCode: 0, Output: strings.Join(logs, "\n")}

	default:
		return ExecutionResult{ExitCode: 1, Output: "未知 fix 目标: " + target}
	}
}

func RunSetupCommand(args []string, style TerminalStyle) ExecutionResult {
	if len(args) == 0 || !strings.EqualFold(args[0], "claude") {
		return ExecutionResult{
			ExitCode: 1,
			Output:   "用法: ai-netguard setup claude [--policy <节点名>] [--countries JP] [--action freeze|terminate|alert] [--dry-run] [--yes] [--force] [--json] [--no-probe]",
		}
	}
	rest := args[1:]
	out := ExecuteClaudeSetup(
		ValueAfter("--policy", rest),
		ValueAfter("--countries", rest),
		ValueAfter("--action", rest),
		HasFlag("--dry-run", rest),
		HasFlag("--force", rest),
		!HasFlag("--no-probe", rest),
		style,
	)
	if HasFlag("--json", rest) {
		return ExecutionResult{ExitCode: out.ExitCode, Output: PrettyJSON(out.Structured)}
	}
	return ExecutionResult{ExitCode: out.ExitCode, Output: out.Text}
}

func ExecuteClaudeSetup(policy, countries, actionStr string, dryRun, force, probeExit bool, style TerminalStyle) ClaudeSetupOutcome {
	settings := config.Load()
	health := platformHealth(settings)
	var exitProbe *models.ExitProbeResult
	var quality *models.ExitIPQuality
	isPureTun := !health.ProxyPortOpen && health.ShadowrocketTunnelUp

	if probeExit && (health.ProxyPortOpen || health.ShadowrocketTunnelUp) {
		pHost, pPort := health.DetectedProxyHost, health.DetectedProxyPort
		if isPureTun {
			pHost, pPort = "", 0
		}
		p := probe.ProbeExitIP("Claude", "https://claude.ai/cdn-cgi/trace", pHost, pPort, settings.ExpectedExitIP, settings.ExpectedExitCountry)
		exitProbe = &p
		quality = probe.ProbeExitIPQuality(pHost, pPort)
	}

	resolvedAction := models.KillSwitchFreeze
	if settings.KillSwitchEnabled {
		resolvedAction = settings.KillSwitchAction
	}
	switch strings.ToLower(actionStr) {
	case "terminate", "sigterm", "kill":
		resolvedAction = models.KillSwitchTerminate
	case "alert", "alertonly":
		resolvedAction = models.KillSwitchAlertOnly
	case "freeze", "sigstop", "suspend":
		resolvedAction = models.KillSwitchFreeze
	}

	probedIP := ""
	probedCountry := ""
	if quality != nil {
		probedIP = quality.IP
		probedCountry = quality.Country
	}
	if exitProbe != nil {
		if probedIP == "" {
			probedIP = exitProbe.IP
		}
		if probedCountry == "" {
			probedCountry = exitProbe.Country
		}
	}
	effCountry := strings.ToUpper(strings.TrimSpace(countries))
	if effCountry == "" && probedCountry != "" {
		effCountry = strings.ToUpper(strings.TrimSpace(probedCountry))
	}

	unsupported := quality != nil && quality.IsUnsupportedForClaude
	datacenter := quality != nil && quality.IsHostingDatacenter

	suggestedFormat := "clash"
	src := strings.ToLower(health.DetectedProxySource + " " + health.DetectedProxyAppName)
	switch {
	case strings.Contains(src, "sing") || strings.Contains(src, "hiddify") || strings.Contains(src, "v2ray") || strings.Contains(src, "nekobox"):
		suggestedFormat = "singbox"
	case strings.Contains(src, "shadowrocket"):
		suggestedFormat = "shadowrocket"
	case strings.Contains(src, "surge"):
		suggestedFormat = "surge"
	}

	polLabel := strings.TrimSpace(policy)
	if polLabel == "" {
		polLabel = "PROXY"
	}
	recommendedRuleCmd := fmt.Sprintf(`ai-netguard rules --format %s --policy "%s" --services claude,openai,cursor,gemini`, suggestedFormat, polLabel)

	var appliedSteps, warnings []string
	if quality != nil && quality.RiskHint != "" {
		warnings = append(warnings, quality.RiskHint)
	} else if !health.ProxyPortOpen && !health.ShadowrocketTunnelUp {
		warnings = append(warnings, fmt.Sprintf("本地代理端口 %s:%d 与 TUN 隧道均未在线，无法校验当前出口是否为静态 ISP IP。", health.DetectedProxyHost, health.DetectedProxyPort))
	}

	if unsupported && !force && !dryRun {
		msg := fmt.Sprintf("当前出口地区 %s 不受 Claude 支持，已中止写入基准 IP。请先在代理客户端切换至美/日/英/新静态 ISP 节点后重试（或附加 --force 强制跳过）。", probedCountry)
		card := RenderCard("Claude 防封引导 — 地区风险拦截", style.BoldRed("✖ 已拦截"), []string{
			fmt.Sprintf("%s %s (%s) · %s", style.Dim("当前出口:"), probedIP, probedCountry, quality.Verdict),
			msg,
		}, style.CardWidth, ToneRed, style)
		structured := map[string]any{
			"dryRun":                 false,
			"applied":                false,
			"blockedReason":          msg,
			"exitIP":                 probedIP,
			"exitCountry":            probedCountry,
			"ispQuality":             quality,
			"recommendedRuleCommand": recommendedRuleCmd,
		}
		return ClaudeSetupOutcome{
			ExitCode:   2,
			Text:       card,
			Markdown:   fmt.Sprintf("### Claude Anti-Ban Setup — Blocked\n\n- **Exit:** `%s` (%s)\n- **Reason:** %s", probedIP, probedCountry, msg),
			Structured: structured,
		}
	}

	if !dryRun {
		_, _ = config.Snapshot("setup claude", []string{config.ConfigURL(), config.ClaudeSettingsPath()}, "")
		if !health.ProxyPortOpen && !settings.AutoDetectProxy {
			settings.AutoDetectProxy = true
			appliedSteps = append(appliedSteps, "已开启自动识别系统/本地代理端口")
		}
		settings.KillSwitchEnabled = true
		settings.KillSwitchAction = resolvedAction
		settings.KillSwitchOnExitIPDrift = true
		if settings.ExitProbeIntervalSeconds > 10 {
			settings.ExitProbeIntervalSeconds = 10
		}
		appliedSteps = append(appliedSteps, fmt.Sprintf("已开启断网防漏保护（%s）与出口 IP 漂移联动（每 %ds 探测）", resolvedAction.ShortLabel(), int(settings.ExitProbeIntervalSeconds)))

		if idx := findAppIndex(settings.MonitoredApps, "claude"); idx >= 0 {
			settings.MonitoredApps[idx].Enabled = true
			settings.MonitoredApps[idx].IsPriority = true
			settings.MonitoredApps[idx].RequireExplicitProxy = true
			settings.MonitoredApps[idx].ProtectWithKillSwitch = true
			settings.MonitoredApps[idx].FreezeOnExitIPChange = true
			if effCountry != "" {
				settings.MonitoredApps[idx].ExpectedCountries = effCountry
			}
			if strings.TrimSpace(policy) != "" {
				settings.MonitoredApps[idx].CustomPolicyName = strings.TrimSpace(policy)
			}
		}
		if effCountry != "" {
			appliedSteps = append(appliedSteps, fmt.Sprintf("已为 Claude 开启：严格代理检测 + 换 IP 自动冻结(锁IP) + 允许国家 [%s]", effCountry))
		} else {
			warnings = append(warnings, "未能探测到当前出口国家，已跳过地区锁定（连通代理后可点击「固定当前 IP」自动识别当前国家）。")
			appliedSteps = append(appliedSteps, "已为 Claude 开启：严格代理检测 + 换 IP 自动冻结(锁IP)（未写死国家，出口连通后可自动锁区）")
		}

		if probedIP != "" {
			settings.ExpectedExitIP = probedIP
			if probedCountry != "" {
				settings.ExpectedExitCountry = probedCountry
			} else if effCountry != "" {
				settings.ExpectedExitCountry = effCountry
			}
			appliedSteps = append(appliedSteps, fmt.Sprintf("已锁定基准静态出口: %s (%s)", settings.ExpectedExitIP, settings.ExpectedExitCountry))
		}
		if isPureTun {
			appliedSteps = append(appliedSteps, "纯 TUN 模式无需写死本地端口到 ~/.claude/settings.json，已由 TUN 路由监控与断网锁护航")
		} else if msg, err := config.ToggleClaudeCLIProxyLock(true, health.DetectedProxyHost, health.DetectedProxyPort); err == nil {
			appliedSteps = append(appliedSteps, msg)
		} else {
			warnings = append(warnings, "Claude CLI 代理死绑失败: "+err.Error())
		}
		_ = config.Save(settings)
	} else {
		countryDesc := "待连通后锁定当前国家"
		if effCountry != "" {
			countryDesc = "允许国家 [" + effCountry + "]"
		}
		cliPlan := fmt.Sprintf("将死绑 ~/.claude/settings.json 至 %s:%d", health.DetectedProxyHost, health.DetectedProxyPort)
		if isPureTun {
			cliPlan = "检测到纯 TUN 模式：不改写 ~/.claude/settings.json，由 TUN 路由监控与断网锁护航"
		}
		appliedSteps = []string{
			fmt.Sprintf("将开启断网保护（%s）+ 出口 IP 漂移联动", resolvedAction.ShortLabel()),
			fmt.Sprintf("将为 Claude 开启：严检虚拟隧道/代理 + 换 IP 自动冻结(锁IP)（%s）", countryDesc),
			cliPlan,
		}
	}

	afterReport := CollectAuditPayload(false, exitProbe).Report
	afterGrade, _ := GradeFor(afterReport.Score)

	var cardLines []string
	cardLines = append(cardLines, fmt.Sprintf("%s  %s (%s:%d)", style.Dim("代理通道:"), health.DetectedProxySource, health.DetectedProxyHost, health.DetectedProxyPort))
	if probedIP != "" {
		cardLines = append(cardLines, fmt.Sprintf("%s  %s (%s)", style.Dim("当前出口:"), probedIP, probedCountry))
	}
	for _, w := range warnings {
		cardLines = append(cardLines, style.Amber("⚠ "+w))
	}
	for _, s := range appliedSteps {
		cardLines = append(cardLines, "  "+style.Green("✓")+" "+s)
	}
	cardLines = append(cardLines, fmt.Sprintf("%s  %d/100 (Grade %s)", style.Dim("当前体检:"), afterReport.Score, afterGrade))
	cardLines = append(cardLines, fmt.Sprintf("%s  %s", style.Dim("分流规则:"), style.Brand(recommendedRuleCmd)))

	tone := ToneGreen
	if datacenter || unsupported {
		tone = ToneAmber
	}
	badge := style.BoldGreen("已就绪 ✓")
	if dryRun {
		badge = style.Amber("Dry-Run 预览")
	} else if datacenter {
		badge = style.Amber("已启用 · 建议换 ISP 节点")
	}
	card := RenderCard("Claude 防封网络环境一键配置", badge, cardLines, style.CardWidth, tone, style)

	mdLines := []string{
		fmt.Sprintf("### Claude Anti-Ban Setup (%s)", map[bool]string{true: "Dry-Run Preview", false: "Applied"}[dryRun]),
		fmt.Sprintf("- **Exit IP:** `%s` (`%s`)", probedIP, probedCountry),
		fmt.Sprintf("- **Audit Score:** **%d/100 (Grade %s)**", afterReport.Score, afterGrade),
	}
	for _, s := range appliedSteps {
		mdLines = append(mdLines, "- "+s)
	}

	structured := map[string]any{
		"dryRun":     dryRun,
		"applied":    !dryRun,
		"auditScore": afterReport.Score,
		"auditGrade": afterGrade,
		"proxy": map[string]any{
			"source":   health.DetectedProxySource,
			"host":     health.DetectedProxyHost,
			"port":     health.DetectedProxyPort,
			"portOpen": health.ProxyPortOpen,
		},
		"exitIP":                 probedIP,
		"exitCountry":            probedCountry,
		"ispQuality":             quality,
		"appliedSteps":           appliedSteps,
		"warnings":               warnings,
		"recommendedRuleCommand": recommendedRuleCmd,
	}

	return ClaudeSetupOutcome{
		ExitCode:   0,
		Text:       card,
		Markdown:   strings.Join(mdLines, "\n"),
		Structured: structured,
	}
}

// runPatchNoResolveCommand: rules --patch-no-resolve <.conf> → 同目录 *.fixed.conf，不覆盖原文件。
func runPatchNoResolveCommand(confPath string, style TerminalStyle) ExecutionResult {
	confPath = strings.TrimSpace(confPath)
	if confPath == "" {
		return ExecutionResult{ExitCode: 1, Output: "✖ 缺少 --patch-no-resolve 的文件路径"}
	}
	lower := strings.ToLower(confPath)
	if strings.HasSuffix(lower, ".db") || strings.Contains(confPath, "Mobile Documents") {
		return ExecutionResult{ExitCode: 1, Output: "✖ 安全拦截：不要直接处理 iCloud 托管的 .db，请先在 Shadowrocket 导出纯文本 .conf"}
	}
	raw, err := os.ReadFile(confPath)
	if err != nil {
		return ExecutionResult{ExitCode: 1, Output: "✖ 无法读取配置文件: " + err.Error()}
	}
	patched, changed := rules.PatchNoResolve(string(raw))
	outPath := filepath.Join(filepath.Dir(confPath), strings.TrimSuffix(filepath.Base(confPath), filepath.Ext(confPath))+".fixed.conf")
	if err := os.WriteFile(outPath, []byte(patched), 0o644); err != nil {
		return ExecutionResult{ExitCode: 1, Output: "✖ 写入失败: " + err.Error()}
	}
	return ExecutionResult{ExitCode: 0, Output: fmt.Sprintf(`%s 已为 %d 条规则追加 no-resolve（行数不变，其他段原样保留）
原文件：%s
结果：%s
注意：若原文件来自订阅，订阅更新会覆盖修改；请把 .fixed.conf 作为本地配置使用，或关闭订阅自动更新。`, style.Green("✓"), changed, confPath, outPath)}
}

func RunRulesCommand(args []string, style TerminalStyle) ExecutionResult {
	if p := ValueAfter("--patch-no-resolve", args); p != "" {
		return runPatchNoResolveCommand(p, style)
	}
	fmtStr := ValueAfter("--format", args)
	if fmtStr == "" {
		fmtStr = "clash"
	}
	format, ok := rules.ParseFormat(fmtStr)
	if !ok {
		return ExecutionResult{ExitCode: 1, Output: fmt.Sprintf("未知格式: %s（支持 clash | singbox | shadowrocket | surge | quantumultx | loon | surfboard）", fmtStr)}
	}
	policy := ValueAfter("--policy", args)
	if policy == "" {
		policy = "PROXY"
	}
	servicesRaw := ValueAfter("--services", args)
	if servicesRaw == "" {
		servicesRaw = "claude,openai,cursor"
	}
	services := map[models.RuleServiceGroup]bool{}
	for _, tok := range strings.Split(servicesRaw, ",") {
		if svc, ok := rules.ParseServiceGroup(tok); ok {
			services[svc] = true
		}
	}
	if len(services) == 0 {
		services[models.ServiceClaude] = true
		services[models.ServiceOpenAI] = true
		services[models.ServiceCursor] = true
	}

	perService := map[models.RuleServiceGroup]string{}
	if sp := ValueAfter("--service-policy", args); sp != "" {
		for _, pair := range strings.Split(sp, ",") {
			kv := strings.SplitN(pair, "=", 2)
			if len(kv) != 2 {
				continue
			}
			if svc, ok := rules.ParseServiceGroup(kv[0]); ok {
				perService[svc] = strings.TrimSpace(kv[1])
			}
		}
	}

	generated := rules.Generate(format, services, policy, perService)
	if outPath := ValueAfter("--out", args); outPath != "" {
		if err := os.MkdirAll(filepath.Dir(outPath), 0o755); err != nil {
			return ExecutionResult{ExitCode: 1, Output: "写入失败: " + err.Error()}
		}
		if err := os.WriteFile(outPath, []byte(generated), 0o644); err != nil {
			return ExecutionResult{ExitCode: 1, Output: "写入失败: " + err.Error()}
		}
		return ExecutionResult{ExitCode: 0, Output: fmt.Sprintf("  %s 已生成 %s 规则至 %s（%d 字符）", style.Green("✓"), format, outPath, len(generated))}
	}
	if HasFlag("--export", args) {
		p, err := rules.ExportToDownloads(generated, format)
		if err != nil {
			return ExecutionResult{ExitCode: 1, Output: "导出失败: " + err.Error()}
		}
		return ExecutionResult{ExitCode: 0, Output: fmt.Sprintf("  %s 已导出 %s 规则至 %s", style.Green("✓"), format, p)}
	}
	return ExecutionResult{ExitCode: 0, Output: generated}
}

func DryRunOutput(asJSON bool, style TerminalStyle) ExecutionResult {
	settings := config.Load()
	health := platformHealth(settings)
	rep := audit.RunKillSwitchDryRun(settings, health)
	if asJSON {
		return ExecutionResult{ExitCode: boolCode(rep.OverallPassed), Output: PrettyJSON(rep)}
	}
	var lines []string
	for _, st := range rep.Steps {
		mark := style.Red("✖ FAIL")
		if st.Passed {
			mark = style.Green("✓ PASS")
		}
		lines = append(lines, fmt.Sprintf("%s  %s", mark, style.Bold(st.Title)))
		lines = append(lines, "        "+st.Detail)
	}
	badge := style.BoldRed("存在异常")
	tone := ToneRed
	if rep.OverallPassed {
		badge = style.BoldGreen("全部通过")
		tone = ToneGreen
	}
	return ExecutionResult{
		ExitCode: boolCode(rep.OverallPassed),
		Output:   RenderCard("Kill Switch 沙盒演练", badge, lines, style.CardWidth, tone, style),
	}
}

func boolCode(ok bool) int {
	if ok {
		return 0
	}
	return 1
}

func InstallCLI(customDir string) (string, error) {
	exe, err := os.Executable()
	if err != nil {
		return "", err
	}
	targetDir := strings.TrimSpace(customDir)
	if targetDir == "" {
		if runtime.GOOS == "windows" {
			la := os.Getenv("LOCALAPPDATA")
			if la == "" {
				la, _ = os.UserHomeDir()
			}
			targetDir = filepath.Join(la, "AINetGuard", "bin")
		} else {
			home, _ := os.UserHomeDir()
			targetDir = filepath.Join(home, ".local", "bin")
		}
	}
	if err := os.MkdirAll(targetDir, 0o755); err != nil {
		return "", err
	}

	binName := "ai-netguard"
	if runtime.GOOS == "windows" {
		binName = "ai-netguard.exe"
	}
	dst := filepath.Join(targetDir, binName)
	if !strings.EqualFold(exe, dst) {
		srcFile, err := os.Open(exe)
		if err != nil {
			return "", err
		}
		defer srcFile.Close()
		tmp := dst + ".tmp"
		outFile, err := os.OpenFile(tmp, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o755)
		if err != nil {
			return "", err
		}
		if _, err := io.Copy(outFile, srcFile); err != nil {
			_ = outFile.Close()
			_ = os.Remove(tmp)
			return "", err
		}
		_ = outFile.Close()
		_ = os.Remove(dst)
		if err := os.Rename(tmp, dst); err != nil {
			return "", err
		}
	}

	if runtime.GOOS == "windows" {
		addWindowsUserPath(targetDir)
	}
	return fmt.Sprintf("已安装 CLI 至 %s", dst), nil
}

func addWindowsUserPath(dir string) {
	if runtime.GOOS != "windows" {
		return
	}
	ps := fmt.Sprintf(`$p=[Environment]::GetEnvironmentVariable('Path','User'); if ($p -notlike '*%s*') { [Environment]::SetEnvironmentVariable('Path', ($p.TrimEnd(';') + ';%s').TrimStart(';'), 'User') }`, dir, dir)
	_ = exec.Command("powershell", "-NoProfile", "-Command", ps).Run()
}

func ResolvedExecutablePath() string {
	if runtime.GOOS == "windows" {
		la := os.Getenv("LOCALAPPDATA")
		if la != "" {
			cand := filepath.Join(la, "AINetGuard", "bin", "ai-netguard.exe")
			if _, err := os.Stat(cand); err == nil {
				return cand
			}
		}
	}
	if exe, err := os.Executable(); err == nil {
		return exe
	}
	return "ai-netguard"
}

func ClaudeMCPAddCommand() string {
	return fmt.Sprintf(`claude mcp add ai-netguard -- "%s" mcp`, ResolvedExecutablePath())
}

func MCPJSONSnippet() string {
	obj := map[string]any{
		"mcpServers": map[string]any{
			"ai-netguard": map[string]any{
				"command": ResolvedExecutablePath(),
				"args":    []string{"mcp"},
			},
		},
	}
	return PrettyJSON(obj)
}

func RunMCPInstallCommand(args []string, style TerminalStyle) ExecutionResult {
	clientRaw := strings.ToLower(ValueAfter("--client", args))
	if clientRaw == "" {
		clientRaw = "claude"
	}
	dryRun := HasFlag("--dry-run", args)
	home, _ := os.UserHomeDir()

	var targetPath, clientName string
	switch clientRaw {
	case "claude", "claude-code":
		clientName = "Claude Code"
		targetPath = filepath.Join(home, ".claude.json")
	case "cursor":
		clientName = "Cursor"
		targetPath = filepath.Join(home, ".cursor", "mcp.json")
	case "antigravity", "agy":
		clientName = "Antigravity"
		targetPath = filepath.Join(home, ".gemini", "antigravity", "mcp_config.json")
	default:
		return ExecutionResult{ExitCode: 1, Output: fmt.Sprintf("不支持的 --client: %s（可选: claude | cursor | antigravity）", clientRaw)}
	}

	exePath := ResolvedExecutablePath()
	entry := map[string]any{
		"command": exePath,
		"args":    []string{"mcp"},
	}

	root := map[string]any{}
	if raw, err := os.ReadFile(targetPath); err == nil {
		_ = json.Unmarshal(raw, &root)
	}
	servers, _ := root["mcpServers"].(map[string]any)
	if servers == nil {
		servers = map[string]any{}
	}
	servers["ai-netguard"] = entry
	root["mcpServers"] = servers

	if dryRun {
		return ExecutionResult{
			ExitCode: 0,
			Output: fmt.Sprintf("Dry-Run（未写入）→ 目标文件: %s\n%s",
				config.ShortenHome(targetPath),
				PrettyJSON(map[string]any{"mcpServers": map[string]any{"ai-netguard": entry}})),
		}
	}

	_, _ = config.Snapshot("mcp install "+clientRaw, []string{targetPath}, "")
	out, err := json.MarshalIndent(root, "", "  ")
	if err != nil {
		return ExecutionResult{ExitCode: 1, Output: "序列化 JSON 失败: " + err.Error()}
	}
	if err := config.WriteFileAtomic(targetPath, out); err != nil {
		return ExecutionResult{ExitCode: 1, Output: "写入失败: " + err.Error()}
	}
	return ExecutionResult{
		ExitCode: 0,
		Output: RenderCard("已安装 AI NetGuard MCP Server", style.Green("✓ "+clientName), []string{
			fmt.Sprintf("%s %s", style.Dim("配置文件:"), config.ShortenHome(targetPath)),
			fmt.Sprintf("%s %s mcp", style.Dim("启动命令:"), exePath),
			fmt.Sprintf("%s ai-netguard fix undo", style.Dim("撤销变更:")),
		}, style.CardWidth, ToneGreen, style),
	}
}

func RunLiveSnapshotDump() {
	s := config.Load()
	h := platformHealth(s)
	procs := platform.CollectProcesses()
	pidToApp, pidToName := platform.BuildProcessMap(procs, s.MonitoredApps)
	conns := probe.CollectConnections(pidToApp, pidToName, h.DetectedProxyHost, h.DetectedProxyPort, h, nil)
	fmt.Printf("Proxy: %s (%s:%d) open=%v\n", h.DetectedProxySource, h.DetectedProxyHost, h.DetectedProxyPort, h.ProxyPortOpen)
	fmt.Printf("Tunnels: %d (VPN/TUN=%v, TS=%v, Intranet=%v)\n", len(h.ActiveTunnels), h.ShadowrocketTunnelUp, h.TailscaleTunnelUp, h.ATrustTunnelUp)
	fmt.Printf("Matched PIDs: %d\n", len(pidToApp))
	for appID, list := range conns {
		fmt.Printf("  App %s: %d connections\n", appID, len(list))
	}
}

func HelpText(style TerminalStyle) string {
	rows := [][]string{
		{style.Brand("ai-netguard"), "启动后台托盘 + 本地 Web 控制台看板"},
		{style.Brand("ai-netguard tui"), "进入全屏实时交互终端看板 (tui / watch)"},
		{style.Brand("ai-netguard daemon"), "无界面后台守护模式（启动 Web 看板但不弹窗）"},
		{style.Brand("ai-netguard setup claude"), "首次一键配置 Claude 防封环境（校验静态 ISP + 锁IP + 断网锁）"},
		{style.Brand("ai-netguard status"), "输出代理、隧道、AI 进程表格 [--json] [--no-probe]"},
		{style.Brand("ai-netguard audit"), "运行 7 项分级体检 [--fix [--yes|--dry-run]] [--json]"},
		{style.Brand("ai-netguard fix <目标>"), "修复项: kill-switch | ip-lock | app-proxy | claude-cli | lock-exit | proxy | geo | all"},
		{style.Brand("ai-netguard fix undo"), "撤销最近一次配置修改 [--list 查看历史]"},
		{style.Brand("ai-netguard rules"), "生成 7 种客户端分流规则 [--format clash|singbox|... --policy ... --export]"},
		{style.Brand("ai-netguard dry-run"), "执行无破坏 3 步断网保护沙盒演练 [--json]"},
		{style.Brand("ai-netguard install-cli"), "安装到 PATH 并写入用户环境变量"},
		{style.Brand("ai-netguard mcp install"), "一键注册 MCP 到 --client claude|cursor|antigravity [--dry-run]"},
		{style.Brand("ai-netguard mcp"), "启动 stdio MCP Server (JSON-RPC 2025-03-26)"},
	}
	card := RenderCard(
		"AI NetGuard Windows CLI & MCP Server v"+models.AppVersion,
		style.Muted("全局参数: --color / --no-color"),
		[]string{
			"Windows 版内置系统托盘、本地 Web 液态玻璃看板、全屏 TUI、CLI 与 MCP Server。",
			"所有 `fix` / `audit --fix` / `mcp install` 修改前均会自动备份并支持 `fix undo` 还原。",
		},
		style.CardWidth,
		ToneBrand,
		style,
	)
	return card + "\n\n" + RenderTable([]TableColumn{{"命令"}, {"说明"}}, rows, style)
}

func PrettyJSON(v any) string {
	b, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return "{}"
	}
	return string(b)
}

func ValueAfter(flag string, args []string) string {
	for i := 0; i+1 < len(args); i++ {
		if args[i] == flag {
			return args[i+1]
		}
	}
	return ""
}

func HasFlag(flag string, args []string) bool {
	for _, a := range args {
		if a == flag {
			return true
		}
	}
	return false
}

func findAppIndex(apps []models.MonitoredAppConfig, appID string) int {
	low := strings.ToLower(strings.TrimSpace(appID))
	for i, a := range apps {
		if strings.ToLower(a.ID) == low || strings.ToLower(a.Name) == low {
			return i
		}
	}
	return -1
}

func appIDList(apps []models.MonitoredAppConfig) string {
	ids := make([]string, 0, len(apps))
	for _, a := range apps {
		ids = append(ids, a.ID)
	}
	return strings.Join(ids, ", ")
}
