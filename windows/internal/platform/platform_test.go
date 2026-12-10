package platform

import (
	"testing"

	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

func TestBuildProcessMapAndShellBoundary(t *testing.T) {
	apps := []models.MonitoredAppConfig{
		{
			ID:              "claude",
			Name:            "Claude",
			ProcessPatterns: []string{"claude.exe", "claude", "@anthropic-ai/claude-code"},
			Enabled:         true,
		},
	}

	entries := map[int32]ProcessEntry{
		100: {PID: 100, PPID: 1, ExecutableBasename: "explorer.exe", Args: "explorer.exe"},
		200: {PID: 200, PPID: 100, ExecutableBasename: "powershell.exe", Args: "powershell.exe"},
		300: {PID: 300, PPID: 200, ExecutableBasename: "node.exe", Args: `node.exe C:\Users\user\AppData\Roaming\npm\node_modules\@anthropic-ai\claude-code\cli.js`},
		301: {PID: 301, PPID: 300, ExecutableBasename: "rg.exe", Args: "rg.exe --files"},
		400: {PID: 400, PPID: 200, ExecutableBasename: "curl.exe", Args: "curl.exe https://example.com"},
	}

	pidToApp, _ := BuildProcessMap(entries, apps)
	if pidToApp[300] != "claude" {
		t.Fatalf("expected node claude-code child to map to claude, got %q", pidToApp[300])
	}
	if pidToApp[301] != "claude" {
		t.Fatalf("expected rg.exe child of claude to inherit claude, got %q", pidToApp[301])
	}
	if pidToApp[400] != "" {
		t.Fatalf("expected sibling curl under powershell not to inherit claude, got %q", pidToApp[400])
	}
}

func TestFindRunningProxyGUI(t *testing.T) {
	entriesDirect := map[int32]ProcessEntry{
		11764: {
			PID:                11764,
			ExecutableBasename: "verge-mihomo.exe",
			ExecutablePath:     `E:\allEnvironment\Clash Verge\verge-mihomo.exe`,
		},
		26244: {
			PID:                26244,
			ExecutableBasename: "clash-verge.exe",
			ExecutablePath:     `E:\allEnvironment\Clash Verge\clash-verge.exe`,
		},
	}
	name, path, ok := FindRunningProxyGUI(entriesDirect, nil)
	if !ok || name != "Clash Verge" || path != `E:\allEnvironment\Clash Verge\clash-verge.exe` {
		t.Fatalf("expected running Clash Verge GUI, got name=%q path=%q ok=%v", name, path, ok)
	}

	entriesCoreOnly := map[int32]ProcessEntry{
		11764: {
			PID:                11764,
			ExecutableBasename: "verge-mihomo.exe",
			ExecutablePath:     `E:\allEnvironment\Clash Verge\verge-mihomo.exe`,
		},
	}
	name, path, ok = FindRunningProxyGUI(entriesCoreOnly, func(p string) bool {
		return p == `E:\allEnvironment\Clash Verge\clash-verge.exe`
	})
	if !ok || name != "Clash Verge" || path != `E:\allEnvironment\Clash Verge\clash-verge.exe` {
		t.Fatalf("expected sibling Clash Verge GUI, got name=%q path=%q ok=%v", name, path, ok)
	}

	if got := CanonicalProxyName("crown-cli.exe"); got != "Crown" {
		t.Fatalf("expected CanonicalProxyName(crown-cli.exe)=Crown, got %q", got)
	}
	entriesCrown := map[int32]ProcessEntry{
		5100: {
			PID:                5100,
			ExecutableBasename: "crown-cli.exe",
			ExecutablePath:     `C:\Program Files\Crown\crown-cli.exe`,
		},
	}
	name, path, ok = FindRunningProxyGUI(entriesCrown, func(p string) bool {
		return p == `C:\Program Files\Crown\Crown.exe`
	})
	if !ok || name != "Crown" || path != `C:\Program Files\Crown\Crown.exe` {
		t.Fatalf("expected sibling Crown GUI, got name=%q path=%q ok=%v", name, path, ok)
	}
}

func TestInvalidateCachesAndEmptySocketShortCircuit(t *testing.T) {
	InvalidateNetworkCaches()
	if got := CollectSockets(nil); len(got) != 0 {
		t.Fatalf("expected empty sockets for nil pids, got %d", len(got))
	}
	if got := CollectSockets(map[int32]bool{}); len(got) != 0 {
		t.Fatalf("expected empty sockets for empty pids, got %d", len(got))
	}
}
