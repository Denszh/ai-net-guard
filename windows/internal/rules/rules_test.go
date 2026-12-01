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
