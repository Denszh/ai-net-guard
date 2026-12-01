package platform

import (
	"path/filepath"
	"strings"

	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

type ProcessEntry struct {
	PID                int32
	PPID               int32
	Args               string
	ExecutablePath     string
	ExecutableBasename string
}

type RawSocket struct {
	PID        int32
	Proto      string // "TCP" | "UDP"
	LocalIP    string
	LocalPort  int
	RemoteIP   string
	RemotePort int
	State      string
}

type SystemProxyInfo struct {
	Enabled  bool
	HTTPHost string
	HTTPPort int
	SOCKSHost string
	SOCKSPort int
}

type FirewallInfo struct {
	Known   bool
	Enabled bool
	Detail  string
}

type InterfaceBytes struct {
	BytesIn  uint64
	BytesOut uint64
}

var ShellNames = map[string]bool{
	"cmd.exe":             true,
	"cmd":                 true,
	"powershell.exe":      true,
	"powershell":          true,
	"pwsh.exe":            true,
	"pwsh":                true,
	"wt.exe":              true,
	"windowsterminal.exe": true,
	"conhost.exe":         true,
	"bash.exe":            true,
	"bash":                true,
	"-bash":               true,
	"sh.exe":              true,
	"sh":                  true,
	"-sh":                 true,
	"zsh":                 true,
	"-zsh":                true,
	"fish":                true,
	"wsl.exe":             true,
	"login":               true,
	"tmux":                true,
	"screen":              true,
}

func CanonicalProxyName(cmd string) string {
	lower := strings.ToLower(cmd)
	switch {
	case strings.Contains(lower, "macpacket") || strings.Contains(lower, "shadowrocket"):
		return "Shadowrocket"
	case strings.Contains(lower, "flclash"):
		return "FlClash"
	case strings.Contains(lower, "verge"):
		return "Clash Verge"
	case strings.Contains(lower, "nyanpasu"):
		return "Clash Nyanpasu"
	case strings.Contains(lower, "mihomo") && strings.Contains(lower, "party"):
		return "Mihomo Party"
	case strings.Contains(lower, "stash"):
		return "Stash"
	case strings.Contains(lower, "mihomo") || strings.Contains(lower, "clash"):
		return "Clash"
	case strings.Contains(lower, "surge"):
		return "Surge"
	case strings.Contains(lower, "quantumult"):
		return "Quantumult X"
	case strings.Contains(lower, "loon"):
		return "Loon"
	case strings.Contains(lower, "surfboard"):
		return "Surfboard"
	case strings.Contains(lower, "hiddify"):
		return "Hiddify"
	case strings.Contains(lower, "sing-box") || strings.Contains(lower, "singbox"):
		return "sing-box"
	case strings.Contains(lower, "v2rayn"):
		return "v2rayN"
	case strings.Contains(lower, "v2ray") || strings.Contains(lower, "xray"):
		return "V2Ray/Xray"
	case strings.Contains(lower, "nekoray") || strings.Contains(lower, "nekobox"):
		return "NekoBox"
	case strings.Contains(lower, "trojan"):
		return "Trojan"
	default:
		base := filepath.Base(cmd)
		return strings.TrimSuffix(base, ".exe")
	}
}

func BuildProcessMap(entries map[int32]ProcessEntry, apps []models.MonitoredAppConfig) (pidToAppID map[int32]string, pidToName map[int32]string) {
	pidToAppID = map[int32]string{}
	pidToName = map[int32]string{}

	var enabled []models.MonitoredAppConfig
	for _, a := range apps {
		if a.Enabled {
			enabled = append(enabled, a)
		}
	}

	for pid, entry := range entries {
		name := entry.ExecutableBasename
		if name == "" {
			name = "pid"
		}
		pidToName[pid] = name
		if app, ok := MatchDirectApp(entry, enabled); ok {
			pidToAppID[pid] = app.ID
		}
	}

	for pid, entry := range entries {
		if _, already := pidToAppID[pid]; already {
			continue
		}
		curPPID := entry.PPID
		depth := 0
		for curPPID > 1 && depth < 10 {
			if appID, ok := pidToAppID[curPPID]; ok {
				pidToAppID[pid] = appID
				break
			}
			parent, exists := entries[curPPID]
			if !exists {
				break
			}
			if ShellNames[strings.ToLower(parent.ExecutableBasename)] {
				break
			}
			curPPID = parent.PPID
			depth++
		}
	}

	return pidToAppID, pidToName
}

func MatchDirectApp(entry ProcessEntry, apps []models.MonitoredAppConfig) (models.MonitoredAppConfig, bool) {
	lowerArgs := strings.ReplaceAll(strings.ToLower(entry.Args), `\`, "/")
	lowerExe := strings.ReplaceAll(strings.ToLower(entry.ExecutablePath), `\`, "/")
	lowerBase := strings.ToLower(entry.ExecutableBasename)
	baseNoExt := strings.TrimSuffix(lowerBase, ".exe")

	for _, app := range apps {
		if app.BundlePath != "" {
			lb := strings.ReplaceAll(strings.ToLower(app.BundlePath), `\`, "/")
			if lowerExe == lb || strings.Contains(lowerArgs, lb) {
				return app, true
			}
		}
		for _, p := range app.ProcessPatterns {
			lp := strings.ReplaceAll(strings.ToLower(strings.TrimSpace(p)), `\`, "/")
			if lp == "" {
				continue
			}
			if strings.Contains(lp, "/") || strings.Contains(lp, `\`) || strings.Contains(lp, " ") {
				if strings.Contains(lowerArgs, lp) || strings.Contains(lowerExe, lp) {
					return app, true
				}
			} else {
				lpNoExt := strings.TrimSuffix(lp, ".exe")
				if lowerBase == lp || baseNoExt == lpNoExt || (strings.ContainsAny(lp, "@-_") && strings.Contains(lowerArgs, lp)) {
					return app, true
				}
			}
		}
	}
	return models.MonitoredAppConfig{}, false
}
