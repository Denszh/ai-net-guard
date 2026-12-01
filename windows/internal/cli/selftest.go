package cli

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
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

func RunSelfTests() bool {
	passed := 0
	failed := 0

	assert := func(name string, cond bool, detail string) {
		if cond {
			passed++
			fmt.Printf("  ✓ %s\n", name)
		} else {
			failed++
			fmt.Printf("  ✖ %s — %s\n", name, detail)
		}
	}

	fmt.Println("AI NetGuard Windows Self-Test Suite")
	fmt.Println(strings.Repeat("─", 54))

	// 1. Classifier & CIDR
	health := models.TunnelHealth{
		DetectedProxyHost:    "127.0.0.1",
		DetectedProxyPort:    7897,
		ShadowrocketTunnelUp: true,
		ShadowrocketIPs:      map[string]bool{"198.18.0.1": true},
		TailscaleIPs:         map[string]bool{"100.64.1.2": true},
		ATrustIPs:            map[string]bool{"10.8.0.5": true},
	}
	assert("Classifier proxyLock", classifier.Classify("127.0.0.1", "127.0.0.1", 7897, "127.0.0.1", 7897, health) == models.RouteProxyLock, "expected proxyLock")
	assert("Classifier localIPC", classifier.Classify("127.0.0.1", "127.0.0.1", 9222, "127.0.0.1", 7897, health) == models.RouteLocalIPC, "expected localIPC")
	assert("Classifier FakeIP 198.18", classifier.Classify("198.18.0.1", "198.18.0.42", 443, "127.0.0.1", 7897, health) == models.RouteShadowrocket, "expected shadowrocketTUN")
	assert("Classifier FakeIP 28.0", classifier.Classify("192.168.1.2", "28.0.1.2", 443, "127.0.0.1", 7897, health) == models.RouteShadowrocket, "expected shadowrocketTUN")
	assert("Classifier Tailscale", classifier.Classify("100.64.1.2", "100.120.224.18", 22, "127.0.0.1", 7897, health) == models.RouteTailscale, "expected tailscale")
	assert("Classifier Intranet", classifier.Classify("10.8.0.5", "10.20.30.40", 443, "127.0.0.1", 7897, health) == models.RouteATrust, "expected aTrust")
	assert("Classifier DirectLeak", classifier.Classify("192.168.1.2", "160.79.104.10", 443, "127.0.0.1", 7897, health) == models.RouteDirectLeak, "expected directLeak")
	roleHealth := models.TunnelHealth{
		LocalIPRoles: map[string]models.InterfaceRole{"198.18.0.1": models.RoleFullTunnel, "192.168.1.2": models.RolePhysical},
	}
	assert("Classifier Clash TUN by route", classifier.Classify("198.18.0.1", "160.79.104.10", 443, "127.0.0.1", 7897, roleHealth) == models.RouteShadowrocket, "expected shadowrocketTUN")
	assert("Classifier physical leak by route", classifier.Classify("192.168.1.2", "160.79.104.10", 443, "127.0.0.1", 7897, roleHealth) == models.RouteDirectLeak, "expected directLeak")
	assert("Classifier Multicast ignored", classifier.Classify("192.168.1.2", "224.0.0.251", 5353, "127.0.0.1", 7897, health) == "", "expected empty")

	// 2. GeoFence & IP drift
	assert("GeoFence allow pass", classifier.EvaluateGeoFence("JP,SG", "", "1.2.3.4", "JP") == "", "unexpected violation")
	assert("GeoFence allow fail", classifier.EvaluateGeoFence("JP", "", "1.2.3.4", "US") != "", "expected violation")
	assert("GeoFence blacklist", classifier.EvaluateGeoFence("!CN,!HK", "", "1.2.3.4", "HK") != "", "expected blacklist hit")
	assert("IPDrift baseline", classifier.EvaluateExitIPDrift("1.2.3.4", "", "5.6.7.8", "JP", true) != "", "expected drift")

	// 3. STUN codec & WebRTC
	tx := []byte{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}
	req := classifier.BuildSTUNBindingRequest(tx)
	assert("STUN request len=20", len(req) == 20, fmt.Sprintf("got %d", len(req)))
	mockResp := []byte{
		0x01, 0x01, 0x00, 0x0C, 0x21, 0x12, 0xA4, 0x42,
		1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12,
		0x00, 0x20, 0x00, 0x08, 0x00, 0x01, 0x90, 0x00,
		203 ^ 0x21, 0 ^ 0x12, 113 ^ 0xA4, 45 ^ 0x42,
	}
	assert("STUN XOR-MAPPED parse", classifier.ParseSTUNBindingResponse(mockResp, tx) == "203.0.113.45", "decode mismatch")
	assert("WebRTC STUN port leak", classifier.IsWebRTCLeakConnection("UDP", 3478, models.RouteDirectLeak), "expected true")
	assert("DNS UDP 53 allowed", !classifier.IsWebRTCLeakConnection("UDP", 53, models.RouteDirectLeak), "expected false")

	// 4. Latency & ISP quality
	pre, st, tot := 0.5, 0.65, 0.7
	lat := probe.ComputeEffectiveLatencyMs(&pre, &st, &tot)
	assert("1-RTT latency calc", lat != nil && *lat == 150, "expected 150ms")
	qDC := probe.ClassifyExitIPQuality("52.1.2.3", "US", "Ashburn", "Amazon AWS", "AWS", "AS16509")
	assert("ISP datacenter detect", qDC.IsHostingDatacenter, "expected datacenter")
	qISP := probe.ClassifyExitIPQuality("203.0.113.1", "JP", "Tokyo", "NTT", "OCN", "AS4713")
	assert("ISP residential clean", !qISP.IsHostingDatacenter && !qISP.IsUnsupportedForClaude, "expected clean")

	// 5. Rules (7 formats)
	svcs := map[models.RuleServiceGroup]bool{models.ServiceClaude: true, models.ServiceGemini: true}
	sp := map[models.RuleServiceGroup]string{models.ServiceClaude: "JP-ISP", models.ServiceGemini: "US-Node"}
	for _, f := range models.AllRuleFormats() {
		out := rules.Generate(f, svcs, "PROXY", sp)
		ok := strings.Contains(out, "claude.ai") && strings.Contains(out, "JP-ISP") && strings.Contains(out, "US-Node")
		if f == models.RuleSingBox {
			var obj map[string]any
			ok = ok && json.Unmarshal([]byte(out), &obj) == nil
		}
		assert("Rules "+string(f), ok, "rule generation mismatch")
	}

	// 6. Process tree & shell boundary
	procs := map[int32]platform.ProcessEntry{
		10: {PID: 10, PPID: 1, ExecutableBasename: "powershell.exe"},
		20: {PID: 20, PPID: 10, ExecutableBasename: "node.exe", Args: "node @anthropic-ai/claude-code"},
		21: {PID: 21, PPID: 20, ExecutableBasename: "rg.exe"},
		30: {PID: 30, PPID: 10, ExecutableBasename: "curl.exe"},
	}
	pMap, _ := platform.BuildProcessMap(procs, config.KnownAICatalog())
	assert("Process tree inheritance + shell boundary", pMap[20] == "claude" && pMap[21] == "claude" && pMap[30] == "", fmt.Sprintf("got %v", pMap))

	// 7. Backup & Undo in temp dir
	tmpDir, err := os.MkdirTemp("", "ainetguard-selftest-*")
	if err == nil {
		defer os.RemoveAll(tmpDir)
		cfgFile := filepath.Join(tmpDir, "config.json")
		bakDir := filepath.Join(tmpDir, "backups")
		_ = os.WriteFile(cfgFile, []byte("before"), 0o644)
		_, _ = config.Snapshot("test", []string{cfgFile}, bakDir)
		_ = os.WriteFile(cfgFile, []byte("after"), 0o644)
		_, uErr := config.UndoLast(bakDir)
		restored, _ := os.ReadFile(cfgFile)
		assert("ConfigBackup snapshot & undo", uErr == nil && string(restored) == "before", "undo mismatch")
	}

	// 8. Audit & Dry-Run
	matched := true
	rep := audit.RunAuditWithFirewall(
		models.AppSettings{ExpectedExitIP: "203.0.113.1", ExpectedExitCountry: "JP"},
		models.TunnelHealth{DetectedProxyHost: "127.0.0.1", DetectedProxyPort: 7897, ProxyPortOpen: true, ShadowrocketTunnelUp: true, ClaudeSettingsBound: true},
		nil,
		&models.ExitProbeResult{IP: "203.0.113.1", Country: "JP", MatchesExpected: &matched},
		&models.WebRTCProbeResult{Status: models.WebRTCSafeBlocked},
		&platform.FirewallInfo{Enabled: true, Detail: "mock firewall enabled"},
	)
	assert("HealthAudit 100/100 score", rep.Score == 100, fmt.Sprintf("got %d", rep.Score))

	dryRep := audit.RunKillSwitchDryRun(config.DefaultSettings(), models.TunnelHealth{DetectedProxyHost: "127.0.0.1", DetectedProxyPort: 7897, ProxyPortOpen: true})
	assert("KillSwitch Dry-Run", dryRep.OverallPassed, fmt.Sprintf("steps=%+v", dryRep.Steps))

	// 9. DisplayWidth CJK alignment
	assert("DisplayWidth CJK=2", DisplayWidth("安全") == 4 && DisplayWidth(PlainStyle().Green("OK")) == 2, "width mismatch")

	_ = time.Now()
	fmt.Println(strings.Repeat("─", 54))
	fmt.Printf("Passed: %d, Failed: %d\n", passed, failed)
	return failed == 0
}
