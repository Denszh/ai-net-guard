package config

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

func AppSupportDir() string {
	if override := strings.TrimSpace(os.Getenv("AINETGUARD_DATA_DIR")); override != "" {
		return override
	}
	if runtime.GOOS == "windows" {
		if appData := strings.TrimSpace(os.Getenv("APPDATA")); appData != "" {
			return filepath.Join(appData, "AINetGuard")
		}
	}
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return filepath.Join(os.TempDir(), "AINetGuard")
	}
	if runtime.GOOS == "darwin" {
		return filepath.Join(home, "Library", "Application Support", "AINetGuard")
	}
	return filepath.Join(home, ".config", "AINetGuard")
}

func ConfigURL() string {
	return filepath.Join(AppSupportDir(), "config.json")
}

func ConfigModTime() time.Time {
	info, err := os.Stat(ConfigURL())
	if err != nil {
		return time.Time{}
	}
	return info.ModTime()
}

func ClaudeSettingsPath() string {
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return filepath.Join(".claude", "settings.json")
	}
	return filepath.Join(home, ".claude", "settings.json")
}

func KnownAICatalog() []models.MonitoredAppConfig {
	return []models.MonitoredAppConfig{
		{
			ID:                    "claude",
			Name:                  "Claude",
			ProcessPatterns:       []string{"claude.exe", "claude", "@anthropic-ai/claude-code"},
			Enabled:               true,
			IsPriority:            true,
			RequireExplicitProxy:  true,
			ProtectWithKillSwitch: true,
			FreezeOnExitIPChange:  true,
			IconSymbol:            "sparkles",
			ProbeURL:              "https://claude.ai/cdn-cgi/trace",
		},
		{
			ID:              "antigravity",
			Name:            "Antigravity",
			ProcessPatterns: []string{"antigravity.exe", "antigravity", "language_server_windows", "language_server_windows_x64.exe", "language_server_macos"},
			Enabled:         true,
			IconSymbol:      "atom",
			ProbeURL:        "https://speed.cloudflare.com/cdn-cgi/trace",
		},
		{
			ID:              "chatgpt",
			Name:            "ChatGPT",
			ProcessPatterns: []string{"chatgpt.exe", "chatgpt"},
			Enabled:         true,
			IconSymbol:      "bubble.left.and.bubble.right",
			ProbeURL:        "https://chatgpt.com/cdn-cgi/trace",
		},
		{
			ID:              "cursor",
			Name:            "Cursor",
			ProcessPatterns: []string{"cursor.exe", "cursor"},
			Enabled:         true,
			IconSymbol:      "cursorarrow.rays",
			ProbeURL:        "https://www.cloudflare.com/cdn-cgi/trace",
		},
		{
			ID:              "windsurf",
			Name:            "Windsurf",
			ProcessPatterns: []string{"windsurf.exe", "windsurf"},
			Enabled:         true,
			IconSymbol:      "wind",
			ProbeURL:        "https://1.1.1.1/cdn-cgi/trace",
		},
		{
			ID:              "zed",
			Name:            "Zed",
			ProcessPatterns: []string{"zed.exe", "zed"},
			Enabled:         true,
			IconSymbol:      "chevron.left.forwardslash.chevron.right",
			ProbeURL:        "https://1.1.1.1/cdn-cgi/trace",
		},
		{
			ID:              "perplexity",
			Name:            "Perplexity",
			ProcessPatterns: []string{"perplexity.exe", "perplexity"},
			Enabled:         true,
			IconSymbol:      "magnifyingglass.circle",
			ProbeURL:        "https://1.1.1.1/cdn-cgi/trace",
		},
		{
			ID:              "poe",
			Name:            "Poe",
			ProcessPatterns: []string{"poe.exe", "poe"},
			Enabled:         true,
			IconSymbol:      "ellipsis.bubble",
			ProbeURL:        "https://1.1.1.1/cdn-cgi/trace",
		},
		{
			ID:              "grokbot",
			Name:            "Grok",
			ProcessPatterns: []string{"grok.exe", "grok"},
			Enabled:         false,
			IconSymbol:      "bolt.shield",
			ProbeURL:        "https://grok.com/cdn-cgi/trace",
		},
		{
			ID:              "codex-cli",
			Name:            "Codex CLI",
			ProcessPatterns: []string{"codex", "codex.exe", "@openai/codex"},
			Enabled:         false,
			IconSymbol:      "terminal",
			ProbeURL:        "https://chatgpt.com/cdn-cgi/trace",
		},
		{
			ID:              "gemini-cli",
			Name:            "Gemini CLI",
			ProcessPatterns: []string{"gemini", "gemini.exe", "@google/gemini-cli"},
			Enabled:         false,
			IconSymbol:      "terminal",
			ProbeURL:        "https://speed.cloudflare.com/cdn-cgi/trace",
		},
		{
			ID:              "opencode",
			Name:            "OpenCode",
			ProcessPatterns: []string{"opencode", "opencode.exe"},
			Enabled:         false,
			IconSymbol:      "terminal",
			ProbeURL:        "https://1.1.1.1/cdn-cgi/trace",
		},
	}
}

func DefaultApps() []models.MonitoredAppConfig {
	catalog := KnownAICatalog()
	var out []models.MonitoredAppConfig
	for _, item := range catalog {
		if item.Enabled || item.ID == "claude" {
			out = append(out, item)
		}
	}
	return out
}

func DefaultSettings() models.AppSettings {
	return models.AppSettings{
		AutoDetectProxy:          true,
		ProxyHost:                "127.0.0.1",
		ProxyPort:                7897,
		RefreshIntervalSeconds:   3.0,
		EnableLeakNotifications:  true,
		ShowSpeedInMenuBar:       true,
		MenuBarDisplayMode:       "globeWithUpDown",
		KillSwitchEnabled:        false,
		KillSwitchAction:         models.KillSwitchFreeze,
		AutoResumeOnProxyRestore: true,
		KillSwitchOnExitIPDrift:  true,
		ExitProbeIntervalSeconds: 15.0,
		ThemeMode:                "darkGlass",
		SettingsLayout:             "sidebar",
		GlassTint:                  0.45,
		AutoCheckUpdates:           true,
		ReceiveBetaUpdates:         false,
		GuardProxyEnabled:          false,
		GuardProxyPort:             18999,
		GuardProxyCacheTTLSeconds:  3.0,
		GuardProxyFailClosedOnQuit: true,
		MonitoredApps:              DefaultApps(),
	}
}

func Load() models.AppSettings {
	path := ConfigURL()
	raw, err := os.ReadFile(path)
	if err != nil {
		def := DefaultSettings()
		_ = Save(def)
		return def
	}

	settings := DefaultSettings()
	settings.MonitoredApps = nil
	if err := json.Unmarshal(raw, &settings); err != nil {
		def := DefaultSettings()
		_ = Save(def)
		return def
	}

	if len(settings.MonitoredApps) == 0 {
		settings.MonitoredApps = DefaultApps()
		_ = Save(settings)
		return settings
	}

	migrated := false
	for i := range settings.MonitoredApps {
		id := settings.MonitoredApps[i].ID
		cur := strings.TrimSpace(settings.MonitoredApps[i].ProbeURL)
		if (id == "antigravity" || id == "gemini-cli") && (cur == "" || cur == "https://1.1.1.1/cdn-cgi/trace") {
			settings.MonitoredApps[i].ProbeURL = models.DefaultProbeURL(id)
			migrated = true
		} else if id == "cursor" && (cur == "" || cur == "https://cursor.com/cdn-cgi/trace") {
			settings.MonitoredApps[i].ProbeURL = models.DefaultProbeURL(id)
			migrated = true
		}
		if settings.MonitoredApps[i].ProbeURL == "" {
			settings.MonitoredApps[i].ProbeURL = models.DefaultProbeURL(id)
			migrated = true
		}
	}
	if settings.ProxyHost == "" {
		settings.ProxyHost = "127.0.0.1"
		migrated = true
	}
	if settings.ProxyPort <= 0 {
		settings.ProxyPort = 7897
		migrated = true
	}
	if settings.RefreshIntervalSeconds <= 0 {
		settings.RefreshIntervalSeconds = 3.0
		migrated = true
	}
	if settings.ExitProbeIntervalSeconds <= 0 {
		settings.ExitProbeIntervalSeconds = 15.0
		migrated = true
	}
	if settings.KillSwitchAction == "" {
		settings.KillSwitchAction = models.KillSwitchFreeze
		migrated = true
	}
	if settings.GuardProxyPort < 1024 || settings.GuardProxyPort > 65535 {
		settings.GuardProxyPort = 18999
		migrated = true
	}
	if settings.GuardProxyCacheTTLSeconds <= 0 {
		settings.GuardProxyCacheTTLSeconds = 3.0
		migrated = true
	}
	if migrated {
		_ = Save(settings)
	}
	return settings
}

func Save(settings models.AppSettings) error {
	dir := AppSupportDir()
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	data, err := json.MarshalIndent(settings, "", "  ")
	if err != nil {
		return err
	}
	return WriteFileAtomic(ConfigURL(), data)
}

func WriteFileAtomic(target string, data []byte) error {
	dir := filepath.Dir(target)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	tmp := fmt.Sprintf("%s.tmp.%d", target, time.Now().UnixNano())
	if err := os.WriteFile(tmp, data, 0o644); err != nil {
		return err
	}
	if err := os.Rename(tmp, target); err != nil {
		// On Windows, Rename fails if target exists in very old edge cases or locks; fallback remove+rename
		_ = os.Remove(target)
		if err2 := os.Rename(tmp, target); err2 != nil {
			_ = os.Remove(tmp)
			return err2
		}
	}
	return nil
}

func ToggleClaudeCLIProxyLock(enable bool, host string, port int) (string, error) {
	settingsPath := ClaudeSettingsPath()
	dir := filepath.Dir(settingsPath)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", err
	}

	root := map[string]any{}
	if raw, err := os.ReadFile(settingsPath); err == nil {
		_ = WriteFileAtomic(settingsPath+".bak", raw)
		_ = json.Unmarshal(raw, &root)
	}

	env, ok := root["env"].(map[string]any)
	if !ok || env == nil {
		env = map[string]any{}
	}

	if enable {
		proxyStr := fmt.Sprintf("http://%s:%d", host, port)
		env["HTTP_PROXY"] = proxyStr
		env["HTTPS_PROXY"] = proxyStr
		if existing, _ := env["NO_PROXY"].(string); strings.TrimSpace(existing) == "" {
			env["NO_PROXY"] = "localhost,127.0.0.1,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,198.18.0.0/15,100.64.0.0/10,.local"
		}
	} else {
		delete(env, "HTTP_PROXY")
		delete(env, "HTTPS_PROXY")
		delete(env, "http_proxy")
		delete(env, "https_proxy")
	}

	root["env"] = env
	out, err := json.MarshalIndent(root, "", "  ")
	if err != nil {
		return "", err
	}
	if err := WriteFileAtomic(settingsPath, out); err != nil {
		return "", err
	}

	if enable {
		return fmt.Sprintf("已将 Claude Code 死绑至 %s:%d", host, port), nil
	}
	return "已解除 Claude Code 代理死绑", nil
}

func CheckClaudeCLISettings(proxyPort int) (bound bool, baseURL string) {
	raw, err := os.ReadFile(ClaudeSettingsPath())
	if err != nil {
		return false, ""
	}
	var root map[string]any
	if err := json.Unmarshal(raw, &root); err != nil {
		return false, ""
	}
	env, ok := root["env"].(map[string]any)
	if !ok {
		return false, ""
	}
	httpsProxy := firstString(env, "HTTPS_PROXY", "https_proxy")
	httpProxy := firstString(env, "HTTP_PROXY", "http_proxy")
	needle := fmt.Sprintf(":%d", proxyPort)
	bound = strings.Contains(httpsProxy, needle) || strings.Contains(httpProxy, needle)
	baseURL = firstString(env, "ANTHROPIC_BASE_URL")
	return bound, baseURL
}

func firstString(m map[string]any, keys ...string) string {
	for _, k := range keys {
		if v, ok := m[k].(string); ok && strings.TrimSpace(v) != "" {
			return v
		}
	}
	return ""
}
