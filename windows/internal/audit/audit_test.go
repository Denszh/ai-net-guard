package audit

import (
	"strings"
	"testing"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/config"
	"github.com/Denszh/ai-net-guard/windows/internal/models"
	"github.com/Denszh/ai-net-guard/windows/internal/platform"
)

func TestRunAuditScoring(t *testing.T) {
	settings := config.DefaultSettings()
	settings.ExpectedExitIP = "203.0.113.10"
	settings.ExpectedExitCountry = "JP"

	health := models.TunnelHealth{
		DetectedProxyHost:    "127.0.0.1",
		DetectedProxyPort:    7897,
		DetectedProxySource:  "系统代理 · Clash Verge",
		ProxyPortOpen:        true,
		ShadowrocketTunnelUp: true,
		ShadowrocketIface:    "Clash",
		ClaudeSettingsBound:  true,
	}
	matched := true
	probe := &models.ExitProbeResult{
		TargetName:      "Claude",
		IP:              "203.0.113.10",
		Country:         "JP",
		MatchesExpected: &matched,
	}
	webrtc := &models.WebRTCProbeResult{
		Status: models.WebRTCSafeBlocked,
		Detail: "公网 UDP STUN 已阻断，无 WebRTC 泄漏",
	}

	report := RunAuditWithFirewall(settings, health, nil, probe, webrtc, &platform.FirewallInfo{Enabled: true, Detail: "mock firewall enabled"})
	if report.Score != 100 {
		t.Fatalf("expected 100 score, got %d (items=%+v)", report.Score, report.Items)
	}
}

func TestRunAuditPureTUNMode(t *testing.T) {
	settings := config.DefaultSettings()
	settings.ExpectedExitIP = "203.0.113.10"
	settings.ExpectedExitCountry = "JP"

	health := models.TunnelHealth{
		DetectedProxyHost:    "127.0.0.1",
		DetectedProxyPort:    7897,
		DetectedProxySource:  "纯 TUN 隧道 · Surflare (Wintun)",
		ProxyPortOpen:        false,
		ShadowrocketTunnelUp: true,
		ShadowrocketIface:    "Wintun",
		ClaudeSettingsBound:  false,
	}
	matched := true
	probe := &models.ExitProbeResult{
		TargetName:      "Claude",
		IP:              "203.0.113.10",
		Country:         "JP",
		MatchesExpected: &matched,
	}
	webrtc := &models.WebRTCProbeResult{
		Status: models.WebRTCSafeBlocked,
		Detail: "公网 UDP STUN 已阻断，无 WebRTC 泄漏",
	}

	report := RunAuditWithFirewall(settings, health, nil, probe, webrtc, &platform.FirewallInfo{Enabled: true, Detail: "mock firewall enabled"})
	if report.Score < 85 {
		t.Fatalf("expected pure-TUN mode score >= 85, got %d (items=%+v)", report.Score, report.Items)
	}
	for _, it := range report.Items {
		if (it.ID == "proxy_port" || it.ID == "cli_bound" || it.ID == "vpn_tun") && !it.Passed {
			t.Fatalf("expected item %s to pass in pure-TUN mode: %+v", it.ID, it)
		}
	}
}

func TestKillSwitchDryRun(t *testing.T) {
	settings := config.DefaultSettings()
	health := models.TunnelHealth{
		DetectedProxyHost: "127.0.0.1",
		DetectedProxyPort: 7897,
		ProxyPortOpen:     true,
	}
	rep := RunKillSwitchDryRun(settings, health)
	if !rep.OverallPassed {
		t.Fatalf("expected dry run to pass, got %+v", rep)
	}
}

func TestRunAuditActiveCliProxyNoWrongAppSuggestion(t *testing.T) {
	settings := config.DefaultSettings()
	health := models.TunnelHealth{
		DetectedProxyHost:    "127.0.0.1",
		DetectedProxyPort:    1235,
		DetectedProxySource:  "系统代理 · Crown",
		DetectedProxyAppName: "Crown",
		DetectedProxyAppPath: "",
		ProxyPortOpen:        true,
		ShadowrocketTunnelUp: false,
	}
	report := RunAuditWithFirewall(settings, health, nil, nil, nil, &platform.FirewallInfo{Enabled: true, Detail: "mock firewall enabled"})
	for _, it := range report.Items {
		if it.ID == "vpn_tun" {
			if it.Passed {
				t.Fatalf("expected vpn_tun to fail when TUN is down")
			}
			if it.FixAction == models.FixLaunchProxyApp {
				t.Fatalf("expected active CLI proxy without GUI not to suggest launching an unrelated GUI app, got fixTitle=%q", it.FixTitle)
			}
			return
		}
	}
	t.Fatalf("vpn_tun item missing from audit report")
}

func TestRunAuditAdvisoryDoesNotReduceScore(t *testing.T) {
	settings := config.DefaultSettings()
	settings.ExpectedExitIP = "36.224.138.53"
	settings.ExpectedExitCountry = "TW"

	health := models.TunnelHealth{
		DetectedProxyHost:    "127.0.0.1",
		DetectedProxyPort:    7897,
		DetectedProxySource:  "系统代理 · Clash Verge",
		ProxyPortOpen:        true,
		ShadowrocketTunnelUp: true,
		ShadowrocketIface:    "Clash",
		ClaudeSettingsBound:  true,
	}
	matched := true
	twProbe := &models.ExitProbeResult{
		TargetName:      "Claude",
		IP:              "36.224.138.53",
		Country:         "TW",
		MatchesExpected: &matched,
	}
	webrtc := &models.WebRTCProbeResult{
		Status: models.WebRTCSafeBlocked,
		Detail: "公网 UDP STUN 已阻断，无 WebRTC 泄漏",
	}
	dnsLeaked := &models.DNSLeakProbeResult{
		Status:    models.DNSLeakLeaked,
		Detail:    "检测到国内 DNS 解析出口 120.222.32.86（China Mobile），可能暴露真实归属地",
		CheckedAt: time.Now(),
	}
	twOffset := 8 * 3600
	twQuality := &models.ExitIPQuality{
		Country:               "TW",
		Timezone:              "Asia/Taipei",
		TimezoneOffsetSeconds: &twOffset,
	}
	nyOffset := -5 * 3600

	report := RunAuditWithExtras(settings, health, nil, twProbe, webrtc, AuditExtras{
		Firewall:      &platform.FirewallInfo{Enabled: true, Detail: "mock firewall enabled"},
		DNSLeak:       dnsLeaked,
		ExitQuality:   twQuality,
		LocalTZName:   "EST",
		LocalTZOffset: &nyOffset,
	})

	if report.Score != 100 {
		t.Fatalf("expected advisory warnings not to reduce 100 score, got %d", report.Score)
	}
	foundDNS, foundTZ := false, false
	for _, it := range report.Items {
		switch it.ID {
		case "dns_leak":
			foundDNS = true
			if !it.IsAdvisory || it.MaxPoints != 0 || it.Passed {
				t.Fatalf("expected dns_leak advisory failure item, got %+v", it)
			}
			if !strings.Contains(it.Guidance, "no-resolve") || !strings.Contains(it.Guidance, "内网") {
				t.Fatalf("expected two-track guidance mentioning no-resolve and 内网, got %q", it.Guidance)
			}
			// L-113: 海外 DoH 风险提示 + 随机域名说明 + Shadowrocket 下的补 no-resolve 修复动作
			if !strings.Contains(it.Guidance, "8.8.8.8/1.1.1.1 常被封锁") || !strings.Contains(it.Detail, "补 no-resolve 本项才会变绿") {
				t.Fatalf("expected overseas-DoH warning in guidance and random-domain note in detail, got guidance=%q detail=%q", it.Guidance, it.Detail)
			}
		case "timezone_match":
			foundTZ = true
			if !it.IsAdvisory || it.MaxPoints != 0 || it.Passed {
				t.Fatalf("expected timezone_match advisory failure item, got %+v", it)
			}
		}
	}
	if !foundDNS || !foundTZ {
		t.Fatalf("missing dns_leak (%v) or timezone_match (%v)", foundDNS, foundTZ)
	}

	splitReport := RunAuditWithExtras(settings, health, nil, twProbe, webrtc, AuditExtras{
		Firewall: &platform.FirewallInfo{Enabled: true, Detail: "mock firewall enabled"},
		DNSLeak: &models.DNSLeakProbeResult{
			Status:    models.DNSLeakSplitRouting,
			Detail:    "代理通道 DNS 正常，直连走国内 DNS",
			CheckedAt: time.Now(),
		},
		ExitQuality:   twQuality,
		LocalTZName:   "CST",
		LocalTZOffset: &twOffset,
	})
	if splitReport.Score != 100 {
		t.Fatalf("expected splitRouting audit score 100, got %d", splitReport.Score)
	}
	for _, it := range splitReport.Items {
		if it.ID == "dns_leak" && !it.Passed {
			t.Fatalf("expected dns_leak to pass under splitRouting, got %+v", it)
		}
	}
}

func TestRunAuditNonClaudeNormalization(t *testing.T) {
	settings := config.DefaultSettings()
	for i := range settings.MonitoredApps {
		if strings.EqualFold(settings.MonitoredApps[i].ID, "claude") {
			settings.MonitoredApps[i].Enabled = false
		}
	}
	settings.ExpectedExitIP = "203.0.113.10"
	settings.ExpectedExitCountry = "JP"

	health := models.TunnelHealth{
		DetectedProxyHost:    "127.0.0.1",
		DetectedProxyPort:    7897,
		DetectedProxySource:  "系统代理 · Clash Verge",
		ProxyPortOpen:        true,
		ShadowrocketTunnelUp: true,
		ShadowrocketIface:    "Clash",
		ClaudeSettingsBound:  false,
	}
	matched := true
	probe := &models.ExitProbeResult{
		TargetName:      "Exit",
		IP:              "203.0.113.10",
		Country:         "JP",
		MatchesExpected: &matched,
	}
	webrtc := &models.WebRTCProbeResult{
		Status: models.WebRTCSafeBlocked,
		Detail: "公网 UDP STUN 已阻断，无 WebRTC 泄漏",
	}

	report := RunAuditWithFirewall(settings, health, nil, probe, webrtc, &platform.FirewallInfo{Enabled: true, Detail: "mock firewall enabled"})
	if report.Score != 100 {
		t.Fatalf("expected normalized 100 score when Claude is disabled, got %d (items=%+v)", report.Score, report.Items)
	}
	coreMax := 0
	for _, it := range report.Items {
		if it.ID == "cli_bound" {
			t.Fatalf("expected cli_bound to be omitted when Claude is disabled, got %+v", it)
		}
		if !it.IsAdvisory {
			coreMax += it.MaxPoints
		}
	}
	if coreMax != 100 {
		t.Fatalf("expected non-advisory max points sum to 100, got %d", coreMax)
	}
}
