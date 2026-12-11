package audit

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/classifier"
	"github.com/Denszh/ai-net-guard/windows/internal/models"
	"github.com/Denszh/ai-net-guard/windows/internal/platform"
	"github.com/Denszh/ai-net-guard/windows/internal/probe"
)

type AuditExtras struct {
	Firewall      *platform.FirewallInfo
	DNSLeak       *models.DNSLeakProbeResult
	ExitQuality   *models.ExitIPQuality
	LocalTZName   string
	LocalTZOffset *int
}

func RunAudit(
	settings models.AppSettings,
	health models.TunnelHealth,
	snapshots []models.AppNetworkSnapshot,
	claudeProbe *models.ExitProbeResult,
	webRTCProbe *models.WebRTCProbeResult,
) models.HealthAuditReport {
	return RunAuditWithExtras(settings, health, snapshots, claudeProbe, webRTCProbe, AuditExtras{})
}

func RunAuditWithFirewall(
	settings models.AppSettings,
	health models.TunnelHealth,
	snapshots []models.AppNetworkSnapshot,
	claudeProbe *models.ExitProbeResult,
	webRTCProbe *models.WebRTCProbeResult,
	fwOverride *platform.FirewallInfo,
) models.HealthAuditReport {
	return RunAuditWithExtras(settings, health, snapshots, claudeProbe, webRTCProbe, AuditExtras{
		Firewall: fwOverride,
	})
}

func RunAuditWithExtras(
	settings models.AppSettings,
	health models.TunnelHealth,
	snapshots []models.AppNetworkSnapshot,
	claudeProbe *models.ExitProbeResult,
	webRTCProbe *models.WebRTCProbeResult,
	extras AuditExtras,
) models.HealthAuditReport {
	fwOverride := extras.Firewall
	usesClaude := settings.HasClaudeEnabled()
	var items []models.HealthCheckItem

	// 1. Local proxy port or pure-TUN channel online (+15 or +20 without Claude)
	proxyMax := 15
	if !usesClaude {
		proxyMax = 20
	}
	isPureTun := !health.ProxyPortOpen && health.ShadowrocketTunnelUp
	proxyPass := health.ProxyPortOpen || health.ShadowrocketTunnelUp
	proxyTitle := "本地代理端口监听"
	proxyDetail := fmt.Sprintf("未检测到活跃本地代理端口 %d", health.DetectedProxyPort)
	var proxyGuidance, proxyFix, proxySec string
	var proxyAct, proxySecAct models.HealthFixAction
	if health.ProxyPortOpen {
		proxyDetail = fmt.Sprintf("%s (%s:%d) 在线", health.DetectedProxySource, health.DetectedProxyHost, health.DetectedProxyPort)
	} else if isPureTun {
		iface := health.ShadowrocketIface
		if iface == "" {
			iface = "TUN"
		}
		proxyTitle = "代理端口 / 纯 TUN 隧道"
		proxyDetail = fmt.Sprintf("纯 TUN 虚拟隧道模式（%s 已接管全网流量，无需本地代理端口）", iface)
	} else {
		proxyGuidance = "① 启动代理或 VPN 客户端（Clash Verge / v2rayN / Surflare 等），开启系统代理端口或 TUN 虚拟网卡 ② 点击「前往代理设置」核对。"
		proxyFix = "前往代理设置"
		proxyAct = models.FixOpenProxySettings
		proxySec = "系统代理"
		proxySecAct = models.FixOpenSystemProxy
	}
	items = append(items, models.HealthCheckItem{
		ID:              "proxy_port",
		Title:           proxyTitle,
		Detail:          proxyDetail,
		Guidance:        proxyGuidance,
		Points:          boolPts(proxyPass, proxyMax),
		MaxPoints:       proxyMax,
		Passed:          proxyPass,
		FixTitle:        proxyFix,
		FixAction:       proxyAct,
		SecondaryTitle:  proxySec,
		SecondaryAction: proxySecAct,
	})

	// 2. VPN / TUN virtual adapter (+15)
	tunPass := health.ShadowrocketTunnelUp
	detName, _, detOK := PreferredProxyApp(health)
	tunDetail := "未检测到 VPN 默认路由隧道（请确认代理软件 TUN 模式已开启）"
	var tunGuidance, tunFix, tunSec string
	var tunAct, tunSecAct models.HealthFixAction
	if tunPass {
		iface := health.ShadowrocketIface
		if iface == "" {
			iface = "Wintun"
		}
		tunDetail = fmt.Sprintf("已挂载 %s 接管默认路由", iface)
	} else {
		tunGuidance = "① 在代理客户端开启「TUN 模式 / 虚拟网卡模式」接管未走系统代理的进程 ② 开启后点击「重新体检」。"
		if detOK {
			tunFix = "打开 " + detName
			tunAct = models.FixLaunchProxyApp
			tunSec = "网络设置"
			tunSecAct = models.FixOpenSystemNetwork
		} else {
			tunFix = "网络设置"
			tunAct = models.FixOpenSystemNetwork
		}
	}
	items = append(items, models.HealthCheckItem{
		ID:              "vpn_tun",
		Title:           "VPN / TUN 虚拟网卡接管",
		Detail:          tunDetail,
		Guidance:        tunGuidance,
		Points:          boolPts(tunPass, 15),
		MaxPoints:       15,
		Passed:          tunPass,
		FixTitle:        tunFix,
		FixAction:       tunAct,
		SecondaryTitle:  tunSec,
		SecondaryAction: tunSecAct,
	})

	// 3. Zero direct leaks (+20 or +25 without Claude)
	leakMax := 20
	if !usesClaude {
		leakMax = 25
	}
	var leakNames []string
	for _, s := range snapshots {
		if s.HasDirectLeak {
			leakNames = append(leakNames, s.Config.Name)
		}
	}
	noLeaks := len(leakNames) == 0
	leakDetail := "当前所有被监控 AI 应用均未发现公网直连"
	var leakGuidance, leakFix, leakSec string
	var leakAct, leakSecAct models.HealthFixAction
	if !noLeaks {
		leakDetail = "发现直连泄漏：" + strings.Join(leakNames, "、")
		leakGuidance = "① 点击「查看泄漏」定位具体直连进程 ② 开启断网保护自动冻结泄漏，或生成防漏规则导入代理软件。"
		if !settings.KillSwitchEnabled {
			leakFix = "开启断网保护"
			leakAct = models.FixEnableKillSwitch
			leakSec = "查看泄漏"
			leakSecAct = models.FixJumpToLeakSessions
		} else {
			leakFix = "查看泄漏"
			leakAct = models.FixJumpToLeakSessions
			leakSec = "生成防漏规则"
			leakSecAct = models.FixJumpToRules
		}
	}
	items = append(items, models.HealthCheckItem{
		ID:              "no_leaks",
		Title:           "零公网直连泄漏",
		Detail:          leakDetail,
		Guidance:        leakGuidance,
		Points:          boolPts(noLeaks, leakMax),
		MaxPoints:       leakMax,
		Passed:          noLeaks,
		FixTitle:        leakFix,
		FixAction:       leakAct,
		SecondaryTitle:  leakSec,
		SecondaryAction: leakSecAct,
	})

	// 4. WebRTC / STUN UDP anti-leak (+10)
	var webrtcApps []string
	for _, s := range snapshots {
		if s.HasWebRTCLeak {
			webrtcApps = append(webrtcApps, s.Config.Name)
		}
	}
	webRTCLeaked := len(webrtcApps) > 0 || (webRTCProbe != nil && webRTCProbe.Status == models.WebRTCLeaked)
	webRTCPass := !webRTCLeaked
	webRTCDetail := "未检测到 WebRTC/STUN UDP 直连泄漏"
	if len(webrtcApps) > 0 {
		webRTCDetail = "发现直连 WebRTC/UDP 套接字：" + strings.Join(webrtcApps, "、")
	} else if webRTCProbe != nil && webRTCProbe.Detail != "" {
		webRTCDetail = webRTCProbe.Detail
	}
	var wGuidance, wFix, wSec string
	var wAct, wSecAct models.HealthFixAction
	if !webRTCPass {
		wGuidance = "① 在代理软件开启 TUN + UDP 转发或禁用 QUIC/STUN 直连 ② 浏览器可关闭 WebRTC 本地/非代理 UDP 候选。"
		if len(webrtcApps) > 0 {
			wFix = "查看泄漏"
			wAct = models.FixJumpToLeakSessions
		} else {
			wFix = "重新测速"
			wAct = models.FixProbeExitNow
		}
		wSec = "生成防漏规则"
		wSecAct = models.FixJumpToRules
	}
	items = append(items, models.HealthCheckItem{
		ID:              "webrtc_leak",
		Title:           "WebRTC / UDP 防泄漏",
		Detail:          webRTCDetail,
		Guidance:        wGuidance,
		Points:          boolPts(webRTCPass, 10),
		MaxPoints:       10,
		Passed:          webRTCPass,
		FixTitle:        wFix,
		FixAction:       wAct,
		SecondaryTitle:  wSec,
		SecondaryAction: wSecAct,
	})

	// 5. Exit IP baseline / geo-fence compliance (+15 or +20 without Claude)
	exitMax := 15
	exitUnsetPts := 10
	if !usesClaude {
		exitMax = 20
		exitUnsetPts = 15
	}
	hasBaseline := settings.ExpectedExitIP != "" || settings.ExpectedExitCountry != ""
	var geoViolation string
	for _, s := range snapshots {
		if s.GeoViolationMessage != "" {
			geoViolation = s.GeoViolationMessage
			break
		}
	}
	var exitPts int
	var exitPass bool
	var exitDetail, exitGuidance, exitFix, exitSec string
	var exitAct, exitSecAct models.HealthFixAction

	if geoViolation != "" {
		exitPts = 0
		exitPass = false
		exitDetail = geoViolation
		exitGuidance = "① 在代理软件切回合规地区节点后点「重新测速」 ② 或点「调整围栏」修改该应用的国家/IP 限制。"
		exitFix = "调整围栏"
		exitAct = models.FixOpenAppsSettings
		exitSec = "重新测速"
		exitSecAct = models.FixProbeExitNow
	} else if hasBaseline {
		matchOk := claudeProbe != nil && claudeProbe.MatchesExpected != nil && *claudeProbe.MatchesExpected
		exitPass = matchOk
		exitPts = boolPts(matchOk, exitMax)
		if matchOk {
			ip := claudeProbe.IP
			if ip == "" {
				ip = settings.ExpectedExitIP
			}
			c := claudeProbe.Country
			if c == "" {
				c = settings.ExpectedExitCountry
			}
			exitDetail = fmt.Sprintf("出口稳定锁定 %s (%s)", ip, c)
		} else {
			curIP, curC := "-", "-"
			if claudeProbe != nil {
				if claudeProbe.IP != "" {
					curIP = claudeProbe.IP
				}
				if claudeProbe.Country != "" {
					curC = claudeProbe.Country
				}
			}
			exitDetail = fmt.Sprintf("出口偏离预期（当前 %s / %s）", curIP, curC)
			exitGuidance = "① 核查代理节点是否发生切换 ② 若新节点可信点「更新基准」，否则切回原节点后重测。"
			if claudeProbe != nil && claudeProbe.IP != "" {
				exitFix = "更新基准"
				exitAct = models.FixLockExitIP
				exitSec = "出口设置"
				exitSecAct = models.FixOpenProxySettings
			} else {
				exitFix = "出口设置"
				exitAct = models.FixOpenProxySettings
				exitSec = "重新测速"
				exitSecAct = models.FixProbeExitNow
			}
		}
	} else {
		exitPts = exitUnsetPts
		exitPass = true
		exitDetail = "尚未锁定基准 IP（建议锁定当前纯净出口以防节点漂移）"
		exitGuidance = "锁定当前纯净出口 IP/国家后，节点意外漂移或回国将立即标红提醒。"
		if claudeProbe != nil && claudeProbe.IP != "" {
			exitFix = "锁定当前 IP"
			exitAct = models.FixLockExitIP
		} else {
			exitFix = "立即测速"
			exitAct = models.FixProbeExitNow
		}
		exitSec = "手动设置"
		exitSecAct = models.FixOpenProxySettings
	}
	items = append(items, models.HealthCheckItem{
		ID:              "exit_baseline",
		Title:           "出口基准与地理围栏",
		Detail:          exitDetail,
		Guidance:        exitGuidance,
		Points:          exitPts,
		MaxPoints:       exitMax,
		Passed:          exitPass,
		FixTitle:        exitFix,
		FixAction:       exitAct,
		SecondaryTitle:  exitSec,
		SecondaryAction: exitSecAct,
	})

	// 6. Claude Code CLI bound to local proxy (+15, only when Claude is enabled)
	if usesClaude {
		cliBound := health.ClaudeSettingsBound
		cliPass := cliBound || isPureTun
		cliDetail := fmt.Sprintf(`%%USERPROFILE%%\.claude\settings.json 已死绑 %s:%d`, health.DetectedProxyHost, health.DetectedProxyPort)
		if health.ClaudeBoundToGuardProxy {
			gPort := settings.GuardProxyPort
			if gPort <= 0 {
				gPort = 18999
			}
			cliDetail = fmt.Sprintf(`%%USERPROFILE%%\.claude\settings.json 已死绑安全闸门 127.0.0.1:%d → %s:%d（事前 0 漏网）`, gPort, health.DetectedProxyHost, health.DetectedProxyPort)
		} else if !cliBound && isPureTun {
			cliDetail = "纯 TUN 模式下终端 CLI 经虚拟网卡接管，无需手动绑定端口（如需事前 0 漏网闸门，需使用提供本地代理端口的客户端）"
		}
		var cliGuidance, cliFix, cliSec string
		var cliAct, cliSecAct models.HealthFixAction
		if !cliPass {
			cliDetail = `~/.claude/settings.json 未死绑本地代理，VPN 关闭时终端 CLI 可能裸连`
			cliGuidance = "一键写入 ~/.claude/settings.json（自动豁免内网 NO_PROXY），防止代理断开时终端 CLI 裸连。"
			cliFix = "一键绑定 CLI"
			cliAct = models.FixBindClaudeCLI
			cliSec = "断网设置"
			cliSecAct = models.FixOpenKillSwitch
		}
		items = append(items, models.HealthCheckItem{
			ID:              "cli_bound",
			Title:           "Claude CLI 代理防漏",
			Detail:          cliDetail,
			Guidance:        cliGuidance,
			Points:          boolPts(cliPass, 15),
			MaxPoints:       15,
			Passed:          cliPass,
			FixTitle:        cliFix,
			FixAction:       cliAct,
			SecondaryTitle:  cliSec,
			SecondaryAction: cliSecAct,
		})
	}

	// 7. Windows Defender Firewall (+10)
	var fw platform.FirewallInfo
	if fwOverride != nil {
		fw = *fwOverride
	} else {
		fw = platform.CheckFirewall()
	}
	fwPass := fw.Enabled
	var fwGuidance, fwFix string
	var fwAct models.HealthFixAction
	if !fwPass {
		fwGuidance = "在 Windows 安全中心「防火墙和网络保护」中开启防火墙，阻止同局域网设备扫描本地代理端口。"
		fwFix = "前往防火墙设置"
		fwAct = models.FixOpenFirewallSettings
	}
	items = append(items, models.HealthCheckItem{
		ID:        "windows_firewall",
		Title:     "Windows 系统防火墙保护",
		Detail:    fw.Detail,
		Guidance:  fwGuidance,
		Points:    boolPts(fwPass, 10),
		MaxPoints: 10,
		Passed:    fwPass,
		FixTitle:  fwFix,
		FixAction: fwAct,
	})

	// 8. Advisory: DNS leak detection (0 pts, non-blocking)
	dnsLeaked := extras.DNSLeak != nil && extras.DNSLeak.Status == models.DNSLeakLeaked
	dnsDetail := "等待测速或点击「刷新体检」检测 DNS 解析出口"
	if extras.DNSLeak != nil && extras.DNSLeak.Detail != "" {
		dnsDetail = extras.DNSLeak.Detail
	}
	var dnsGuidance, dnsFix, dnsSec string
	var dnsAct, dnsSecAct models.HealthFixAction
	isShadowrocketActive := strings.Contains(strings.ToLower(health.DetectedProxySource+" "+detName), "shadowrocket")
	if dnsLeaked {
		if isShadowrocketActive {
			dnsGuidance = "日常开发/需用内网与国内网站（推荐）：保留 system DNS 以免内网、Wi-Fi 认证页失效和国内 CDN 变慢；确保 AI 域名命中 DOMAIN-SUFFIX 代理且 IP-CIDR 带 no-resolve，并关闭浏览器「安全 DNS（DoH）」。\n检查 Shadowrocket [General] 中 dns-direct-system，若为 true 则所有直连域名会绕过 direct-dns-server 直接用系统 DNS，公司网络下会明文发给内网 DNS；建议改为 false，并把 direct-dns-server 设为国内 DoH（https://223.5.5.5/dns-query, https://doh.pub/dns-query）。内网域名用 [Host] 的 server:system 单独保留。\n严格防风控：直连域名用国内 DoH（阿里/腾讯），所有 IP-CIDR/GEOIP/IP-ASN 规则加 no-resolve，让国外域名只在代理远端解析；不要在大陆网络/企业网里把 DNS 改成海外 DoH（8.8.8.8/1.1.1.1 常被封锁，会导致 DNS 直接不可用）。"
			dnsFix = "为配置补 no-resolve"
			dnsAct = models.FixPatchNoResolve
		} else {
			dnsGuidance = "日常开发/需用内网与国内网站（推荐）：无需全局删除系统 DNS，以免内网、Wi-Fi 认证页失效和国内网站变慢；确保 AI 域名走代理规则、IP-CIDR 带 no-resolve，并关闭浏览器「安全 DNS（DoH）」。\n严格防风控/全局代理：在代理客户端开启 Fake-IP 或改用海外加密 DNS（DoH），并为公司内网/局域网域名保留本地 DNS 分流（nameserver-policy / [Host]）；注意不要在大陆网络/企业网里把 DNS 改成海外 DoH（8.8.8.8/1.1.1.1 常被封锁，会导致 DNS 直接不可用）。"
			dnsFix = "生成防漏规则"
			dnsAct = models.FixJumpToRules
		}
		dnsDetail += "\n注：本检测使用随机域名，「生成防漏规则」只保护 AI 域名，随机域名仍会撞上你配置里原有的 IP 规则；需先给整份配置补 no-resolve 本项才会变绿。"
		if detOK {
			dnsSec = "打开 " + detName
			dnsSecAct = models.FixLaunchProxyApp
		} else {
			dnsSec = "重新测速"
			dnsSecAct = models.FixProbeExitNow
		}
	}
	items = append(items, models.HealthCheckItem{
		ID:              "dns_leak",
		Title:           "DNS 防泄露",
		Detail:          dnsDetail,
		Guidance:        dnsGuidance,
		Points:          0,
		MaxPoints:       0,
		Passed:          !dnsLeaked,
		FixTitle:        dnsFix,
		FixAction:       dnsAct,
		SecondaryTitle:  dnsSec,
		SecondaryAction: dnsSecAct,
		IsAdvisory:      true,
	})

	// 9. Advisory: System timezone consistency with exit region (0 pts, non-blocking)
	localTZName := extras.LocalTZName
	var localTZOffset int
	if extras.LocalTZOffset != nil {
		localTZOffset = *extras.LocalTZOffset
		if localTZName == "" {
			localTZName = "UTC"
		}
	} else {
		localTZName, localTZOffset = time.Now().Zone()
	}
	exitCountryHint := ""
	if claudeProbe != nil && claudeProbe.Country != "" {
		exitCountryHint = claudeProbe.Country
	} else if extras.ExitQuality != nil && extras.ExitQuality.Country != "" {
		exitCountryHint = extras.ExitQuality.Country
	}
	tzMatched, tzDetail, tzGuidance := probe.EvaluateTimezoneMatch(localTZName, localTZOffset, extras.ExitQuality, exitCountryHint)
	var tzFix, tzSec string
	var tzAct, tzSecAct models.HealthFixAction
	if !tzMatched {
		tzFix = "日期和时间"
		tzAct = models.FixOpenSystemDateTime
		tzSec = "重新测速"
		tzSecAct = models.FixProbeExitNow
	}
	items = append(items, models.HealthCheckItem{
		ID:              "timezone_match",
		Title:           "时区一致性",
		Detail:          tzDetail,
		Guidance:        tzGuidance,
		Points:          0,
		MaxPoints:       0,
		Passed:          tzMatched,
		FixTitle:        tzFix,
		FixAction:       tzAct,
		SecondaryTitle:  tzSec,
		SecondaryAction: tzSecAct,
		IsAdvisory:      true,
	})

	total := 0
	for _, it := range items {
		total += it.Points
	}
	if total > 100 {
		total = 100
	}
	return models.HealthAuditReport{
		Score:     total,
		Items:     items,
		AuditedAt: time.Now(),
	}
}

func boolPts(ok bool, pts int) int {
	if ok {
		return pts
	}
	return 0
}

// PreferredProxyApp resolves the actively detected proxy client's GUI path when available,
// avoiding suggesting an unrelated installed client if an active CLI daemon (e.g. crown-cli) is running.
func PreferredProxyApp(health models.TunnelHealth) (string, string, bool) {
	if p := strings.TrimSpace(health.DetectedProxyAppPath); p != "" {
		name := strings.TrimSpace(health.DetectedProxyAppName)
		if name == "" {
			name = platform.CanonicalProxyName(p)
		}
		return name, p, true
	}
	if name := strings.TrimSpace(health.DetectedProxyAppName); name != "" {
		if p, ok := platform.ResolveProxyAppPath(name); ok {
			return name, p, true
		}
		if health.ProxyPortOpen {
			return "", "", false
		}
	}
	return platform.DetectedAnyProxyApp()
}

func RunKillSwitchDryRun(settings models.AppSettings, health models.TunnelHealth) models.DryRunReport {
	var steps []models.DryRunStepResult

	// Step 1: Classifier direct-leak detection
	rk := classifier.Classify(
		"192.0.2.10",
		"160.79.104.10",
		443,
		health.DetectedProxyHost,
		health.DetectedProxyPort,
		health,
	)
	step1Pass := rk == models.RouteDirectLeak
	step1Detail := fmt.Sprintf("分类结果异常: %s", rk)
	if step1Pass {
		step1Detail = "成功识别 192.0.2.10 → 160.79.104.10:443 为直连泄漏 (directLeak)"
	}
	steps = append(steps, models.DryRunStepResult{
		ID:     "dry_classify",
		Title:  "1. 模拟公网直连包检测",
		Detail: step1Detail,
		Passed: step1Pass,
	})

	// Step 2: Spawn harmless dummy process and test Freeze/Resume or Terminate
	cmd := spawnDryRunDummyProcess()
	if err := cmd.Start(); err != nil {
		steps = append(steps, models.DryRunStepResult{
			ID:     "dry_spawn",
			Title:  "2. 断网动作信号演练",
			Detail: fmt.Sprintf("无法拉起测试进程: %v", err),
			Passed: false,
		})
	} else {
		pid := int32(cmd.Process.Pid)
		done := make(chan error, 1)
		go func() {
			done <- cmd.Wait()
		}()
		cleanup := func() {
			_ = platform.ResumeProcesses([]int32{pid})
			_ = cmd.Process.Kill()
			select {
			case <-done:
			case <-time.After(500 * time.Millisecond):
			}
		}

		time.Sleep(80 * time.Millisecond)

		switch settings.KillSwitchAction {
		case models.KillSwitchTerminate:
			termed := platform.TerminateProcesses([]int32{pid})
			exited := false
			select {
			case <-done:
				exited = len(termed) > 0
			case <-time.After(500 * time.Millisecond):
			}
			detail := fmt.Sprintf("测试进程 PID %d 未在预期时间内退出", pid)
			if exited {
				detail = fmt.Sprintf("测试进程 PID %d 已响应终止信号干净退出，零残留", pid)
			}
			steps = append(steps, models.DryRunStepResult{
				ID:     "dry_signal",
				Title:  "2. 沙盒进程退出 (Terminate) 演练",
				Detail: detail,
				Passed: exited,
			})
			cleanup()

		default:
			frozen := platform.FreezeProcesses([]int32{pid})
			time.Sleep(80 * time.Millisecond)
			isFrozen := len(frozen) > 0 && platform.IsProcessSuspended(pid)

			resumed := platform.ResumeProcesses([]int32{pid})
			time.Sleep(80 * time.Millisecond)
			stillRunning := true
			select {
			case <-done:
				stillRunning = false
			default:
			}
			isResumed := len(resumed) > 0 && stillRunning

			pass := isFrozen && isResumed
			detail := fmt.Sprintf("挂起/恢复校验异常: frozen=%v, resumed=%v", isFrozen, isResumed)
			if pass {
				detail = fmt.Sprintf("测试进程 PID %d 已验证成功挂起 (Suspended) 并平滑恢复运行", pid)
			}
			steps = append(steps, models.DryRunStepResult{
				ID:     "dry_signal",
				Title:  "2. 沙盒进程冻结 (Suspend) & 解冻 (Resume) 演练",
				Detail: detail,
				Passed: pass,
			})
			cleanup()
		}
	}

	// Step 3: Proxy channel status
	proxyInfo := fmt.Sprintf("%s:%d", health.DetectedProxyHost, health.DetectedProxyPort)
	guardOk := health.ProxyPortOpen
	step3Detail := fmt.Sprintf("代理 %s 当前离线，实际使用时会立即触发断网阻断", proxyInfo)
	if guardOk {
		stateTxt := "待开启总开关"
		if settings.KillSwitchEnabled {
			stateTxt = "已激活"
		}
		step3Detail = fmt.Sprintf("通道 %s 连通正常；当前策略: %s（%s）", proxyInfo, settings.KillSwitchAction.ShortLabel(), stateTxt)
	}
	steps = append(steps, models.DryRunStepResult{
		ID:     "dry_guard",
		Title:  "3. 代理通道与保护策略核验",
		Detail: step3Detail,
		Passed: guardOk,
	})

	overall := true
	for _, st := range steps {
		if !st.Passed {
			overall = false
			break
		}
	}

	return models.DryRunReport{
		Steps:         steps,
		OverallPassed: overall,
		ExecutedAt:    time.Now(),
	}
}

func spawnDryRunDummyProcess() *exec.Cmd {
	exe, err := os.Executable()
	if err == nil {
		base := strings.ToLower(filepath.Base(exe))
		if strings.Contains(base, "ai-netguard") || strings.Contains(base, "ainetguard") {
			return exec.Command(exe, "--sleep-helper", "20")
		}
	}
	if runtime.GOOS == "windows" {
		return exec.Command("cmd", "/C", "ping", "-n", "20", "127.0.0.1")
	}
	return exec.Command("/bin/sleep", "20")
}
