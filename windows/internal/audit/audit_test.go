package audit

import (
	"testing"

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
