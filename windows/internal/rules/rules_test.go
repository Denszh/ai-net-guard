package rules

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

func TestGenerateAll7Formats(t *testing.T) {
	services := map[models.RuleServiceGroup]bool{
		models.ServiceClaude: true,
		models.ServiceGemini: true,
	}
	perService := map[models.RuleServiceGroup]string{
		models.ServiceClaude: "JP-ISP",
		models.ServiceGemini: "US-Node",
	}

	for _, fmtType := range models.AllRuleFormats() {
		out := Generate(fmtType, services, "PROXY", perService)
		if strings.TrimSpace(out) == "" {
			t.Fatalf("empty output for %s", fmtType)
		}
		if !strings.Contains(out, "claude.ai") {
			t.Fatalf("missing claude.ai in %s", fmtType)
		}
		if !strings.Contains(out, "JP-ISP") || !strings.Contains(out, "US-Node") {
			t.Fatalf("missing per-service policies in %s", fmtType)
		}
		if fmtType == models.RuleSingBox {
			var decoded map[string]any
			if err := json.Unmarshal([]byte(out), &decoded); err != nil {
				t.Fatalf("invalid sing-box json: %v", err)
			}
		}
	}
}

func TestPatchNoResolve(t *testing.T) {
	sample := "[General]\ndns-direct-system = true\n[Rule]\nDOMAIN-SUFFIX,openai.com,PROXY\nIP-CIDR,139.159.32.0/22,DIRECT\nGEOIP,CN,DIRECT,no-resolve\n# IP-CIDR,1.2.3.4/32,DIRECT\nIP-CIDR6,2400::/16,DIRECT\nFINAL,PROXY"
	out, changed := PatchNoResolve(sample)
	in := strings.Split(sample, "\n")
	got := strings.Split(out, "\n")
	if changed != 2 || len(got) != len(in) {
		t.Fatalf("changed=%d lines %d→%d", changed, len(in), len(got))
	}
	want := []string{"[General]", "dns-direct-system = true", "[Rule]", "DOMAIN-SUFFIX,openai.com,PROXY",
		"IP-CIDR,139.159.32.0/22,DIRECT,no-resolve", "GEOIP,CN,DIRECT,no-resolve", "# IP-CIDR,1.2.3.4/32,DIRECT",
		"IP-CIDR6,2400::/16,DIRECT,no-resolve", "FINAL,PROXY"}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("line %d: got %q want %q", i, got[i], want[i])
		}
	}
	mixed := "[Rule]\nip-cidr,1.2.3.0/24,DIRECT\nIP-ASN,64512,DIRECT,no-resolve\nGEOIP,LAN,DIRECT\n[Host]\nIP-CIDR,9.9.9.0/24,DIRECT"
	out2, changed2 := PatchNoResolve(mixed)
	if changed2 != 2 || strings.Count(out2, "\n") != strings.Count(mixed, "\n") || strings.Contains(out2, "9.9.9.0/24,DIRECT,no-resolve") {
		t.Fatalf("mixed: changed=%d out=%q", changed2, out2)
	}
	crlf := strings.ReplaceAll(sample, "\n", "\r\n")
	out3, changed3 := PatchNoResolve(crlf)
	if changed3 != 2 || !strings.Contains(out3, "\r\n") || strings.Contains(out3, "\r,no-resolve") || !strings.Contains(out3, "DIRECT,no-resolve\r\n") {
		t.Fatalf("crlf: changed=%d out=%q", changed3, out3)
	}
}
