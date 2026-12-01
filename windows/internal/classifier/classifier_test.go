package classifier

import (
	"testing"

	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

func TestClassifyRoutes(t *testing.T) {
	health := models.TunnelHealth{
		DetectedProxyHost:    "127.0.0.1",
		DetectedProxyPort:    7897,
		ShadowrocketTunnelUp: true,
		ShadowrocketIPs:      map[string]bool{"198.18.0.1": true},
		TailscaleIPs:         map[string]bool{"100.64.1.2": true},
		ATrustIPs:            map[string]bool{"10.8.0.5": true},
	}

	if got := Classify("127.0.0.1", "127.0.0.1", 7897, "127.0.0.1", 7897, health); got != models.RouteProxyLock {
		t.Fatalf("expected proxyLock, got %q", got)
	}
	if got := Classify("127.0.0.1", "127.0.0.1", 9222, "127.0.0.1", 7897, health); got != models.RouteLocalIPC {
		t.Fatalf("expected localIPC, got %q", got)
	}
	if got := Classify("198.18.0.1", "198.18.0.42", 443, "127.0.0.1", 7897, health); got != models.RouteShadowrocket {
		t.Fatalf("expected shadowrocketTUN for Clash Fake-IP 198.18, got %q", got)
	}
	if got := Classify("192.168.1.10", "28.0.1.5", 443, "127.0.0.1", 7897, health); got != models.RouteShadowrocket {
		t.Fatalf("expected shadowrocketTUN for Fake-IP 28.0, got %q", got)
	}
	if got := Classify("100.64.1.2", "100.120.224.18", 22, "127.0.0.1", 7897, health); got != models.RouteTailscale {
		t.Fatalf("expected tailscale, got %q", got)
	}
	if got := Classify("10.8.0.5", "10.20.30.40", 443, "127.0.0.1", 7897, health); got != models.RouteATrust {
		t.Fatalf("expected aTrust, got %q", got)
	}
	if got := Classify("192.168.1.10", "160.79.104.10", 443, "127.0.0.1", 7897, health); got != models.RouteDirectLeak {
		t.Fatalf("expected directLeak, got %q", got)
	}
	if got := Classify("192.168.1.10", "224.0.0.251", 5353, "127.0.0.1", 7897, health); got != "" {
		t.Fatalf("expected empty for multicast noise, got %q", got)
	}
}

// 按网卡角色分类：Clash TUN（198.18 fake-ip）必须是 TUN，不能是内网；物理网卡去公网是直连。
func TestClassifyByInterfaceRole(t *testing.T) {
	health := models.TunnelHealth{
		LocalIPRoles: map[string]models.InterfaceRole{
			"198.18.0.1":   models.RoleFullTunnel,
			"10.8.0.5":     models.RoleSplitTunnel,
			"100.64.1.2":   models.RoleMesh,
			"192.168.1.20": models.RolePhysical,
		},
		LocalSubnets: []models.IPv4Subnet{{Network: IPv4(192, 168, 1, 0), PrefixLen: 24}},
	}
	cases := []struct {
		name, local, remote string
		want                models.RouteKind
	}{
		{"clashFakeIP", "198.18.0.1", "198.18.3.7", models.RouteShadowrocket},
		{"clashRealIP", "198.18.0.1", "160.79.104.10", models.RouteShadowrocket},
		{"corporateVPN", "10.8.0.5", "10.20.30.40", models.RouteATrust},
		{"mesh", "100.64.1.2", "100.120.224.18", models.RouteTailscale},
		{"lanPeer", "192.168.1.20", "192.168.1.1", models.RouteATrust},
		{"physicalPublic", "192.168.1.20", "160.79.104.10", models.RouteDirectLeak},
		{"benchmarkOverPhysical", "192.168.1.20", "198.18.1.5", models.RouteATrust},
	}
	for _, c := range cases {
		if got := Classify(c.local, c.remote, 443, "127.0.0.1", 7897, health); got != c.want {
			t.Fatalf("%s: expected %q, got %q", c.name, c.want, got)
		}
	}
}

func TestGeoFenceAndDrift(t *testing.T) {
	if msg := EvaluateGeoFence("JP,SG", "", "1.2.3.4", "JP"); msg != "" {
		t.Fatalf("unexpected geo violation: %s", msg)
	}
	if msg := EvaluateGeoFence("JP", "", "1.2.3.4", "US"); msg == "" {
		t.Fatalf("expected geo violation for US when JP required")
	}
	if msg := EvaluateGeoFence("!CN,!HK", "", "1.2.3.4", "HK"); msg == "" {
		t.Fatalf("expected geo blacklist violation for HK")
	}
	if msg := EvaluateGeoFence("", "198.51.100.", "198.51.100.12", "US"); msg != "" {
		t.Fatalf("unexpected ip prefix violation: %s", msg)
	}
	if msg := EvaluateExitIPDrift("1.2.3.4", "", "5.6.7.8", "JP", true); msg == "" {
		t.Fatalf("expected exit IP drift warning")
	}
	if msg := EvaluateExitIPDrift("", "1.2.3.4", "5.6.7.8", "JP", true); msg == "" {
		t.Fatalf("expected exit IP jump warning")
	}
	if msg := EvaluateExitIPDrift("1.2.3.4", "", "5.6.7.8", "JP", false); msg != "" {
		t.Fatalf("expected no drift when strict lock off, got %s", msg)
	}
}

func TestSTUNCodecAndWebRTC(t *testing.T) {
	tx := []byte{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}
	req := BuildSTUNBindingRequest(tx)
	if len(req) != 20 {
		t.Fatalf("expected 20 byte STUN request, got %d", len(req))
	}
	// Construct mock XOR-MAPPED-ADDRESS response for 203.0.113.45
	resp := []byte{
		0x01, 0x01, 0x00, 0x0C,
		0x21, 0x12, 0xA4, 0x42,
		1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12,
		0x00, 0x20, 0x00, 0x08,
		0x00, 0x01, 0x90, 0x00,
		203 ^ 0x21, 0 ^ 0x12, 113 ^ 0xA4, 45 ^ 0x42,
	}
	if got := ParseSTUNBindingResponse(resp, tx); got != "203.0.113.45" {
		t.Fatalf("expected 203.0.113.45, got %q", got)
	}

	if !IsWebRTCLeakConnection("UDP", 3478, models.RouteDirectLeak) {
		t.Fatalf("expected STUN 3478 UDP directLeak to be WebRTC leak")
	}
	if IsWebRTCLeakConnection("UDP", 53, models.RouteDirectLeak) {
		t.Fatalf("DNS port 53 should not be flagged as WebRTC leak")
	}
}
