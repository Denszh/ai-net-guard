package cli

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestSelfTestsAndCLICommands(t *testing.T) {
	t.Setenv("AINETGUARD_DATA_DIR", t.TempDir())
	if !RunSelfTests() {
		t.Fatal("RunSelfTests returned false")
	}

	res := RunRulesCommand([]string{"--format", "clash", "--policy", "JP-ISP", "--services", "claude,gemini"}, PlainStyle())
	if res.ExitCode != 0 || !strings.Contains(res.Output, "claude.ai") {
		t.Fatalf("unexpected rules result: %+v", res)
	}

	fixRes := RunFixCommand([]string{"kill-switch", "--on", "--action", "freeze"}, PlainStyle())
	if fixRes.ExitCode != 0 {
		t.Fatalf("fix kill-switch failed: %+v", fixRes)
	}

	undoRes := RunFixCommand([]string{"undo"}, PlainStyle())
	if undoRes.ExitCode != 0 {
		t.Fatalf("fix undo failed: %+v", undoRes)
	}

	statusStr := StatusOutput(true, false, PlainStyle())
	var parsed map[string]any
	if err := json.Unmarshal([]byte(statusStr), &parsed); err != nil {
		t.Fatalf("status json invalid: %v", err)
	}

	setupOutcome := ExecuteClaudeSetup("", "", "", true, false, false, PlainStyle())
	if setupOutcome.ExitCode != 0 || strings.Contains(setupOutcome.Markdown, "[JP]") || strings.Contains(setupOutcome.Text, "[JP]") {
		t.Fatalf("setup claude dry-run should not hardcode [JP] when exit country is unknown: %+v", setupOutcome)
	}
}
