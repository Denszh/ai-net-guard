package mcp

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"

	"github.com/Denszh/ai-net-guard/windows/internal/cli"
	"github.com/Denszh/ai-net-guard/windows/internal/config"
	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

const SupportedProtocolVersion = "2025-03-26"

const Instructions = "AI NetGuard monitors local AI client egress, proxy/VPN tunnels, and Kill Switch protection on Windows. " +
	"For first-time Claude onboarding, call setup_claude_guard(dry_run: true) first to verify whether the current exit IP is a clean static residential/ISP IP in a supported region, confirm the node name and per-app split requirements with the user, then apply setup_claude_guard(dry_run: false). " +
	"Set probe_exit: false on get_network_status or run_health_audit for instant local socket inspection without outbound probe latency. " +
	"Mutating calls via apply_fix or setup_claude_guard automatically snapshot previous configs under %APPDATA%\\AINetGuard\\backups\\; " +
	"call undo_last_fix at any time to revert the most recent configuration change."

type ToolOutcome struct {
	Markdown          string
	StructuredContent map[string]any
	IsError           bool
}

func RunStdioLoop() {
	RunLoopWithIO(os.Stdin, os.Stdout)
}

func RunLoopWithIO(r io.Reader, w io.Writer) {
	reader := bufio.NewReader(r)
	for {
		msgBytes, err := readNextMessage(reader)
		if err != nil {
			if err == io.EOF && len(msgBytes) == 0 {
				break
			}
			if len(msgBytes) == 0 {
				break
			}
		}
		var req map[string]any
		if json.Unmarshal(msgBytes, &req) != nil {
			if err == io.EOF {
				break
			}
			continue
		}
		if resp := HandleMessage(req); resp != nil {
			out, mErr := json.Marshal(resp)
			if mErr == nil {
				_, _ = w.Write(append(out, '\n'))
			}
		}
		if err == io.EOF {
			break
		}
	}
}

func readNextMessage(r *bufio.Reader) ([]byte, error) {
	for {
		b, err := r.ReadByte()
		if err != nil {
			return nil, err
		}
		if b != ' ' && b != '\t' && b != '\r' && b != '\n' {
			_ = r.UnreadByte()
			break
		}
	}

	peek, err := r.Peek(15)
	if err == nil && strings.EqualFold(string(peek), "Content-Length:") {
		contentLen := 0
		for {
			line, lErr := r.ReadString('\n')
			trimmed := strings.TrimSpace(line)
			if trimmed == "" {
				break
			}
			if parts := strings.SplitN(trimmed, ":", 2); len(parts) == 2 && strings.EqualFold(strings.TrimSpace(parts[0]), "Content-Length") {
				contentLen, _ = strconv.Atoi(strings.TrimSpace(parts[1]))
			}
			if lErr != nil {
				return nil, lErr
			}
		}
		if contentLen <= 0 {
			return nil, fmt.Errorf("invalid Content-Length")
		}
		body := make([]byte, contentLen)
		_, rErr := io.ReadFull(r, body)
		return body, rErr
	}

	line, lErr := r.ReadBytes('\n')
	line = bytes.TrimSpace(line)
	return line, lErr
}

func HandleMessage(req map[string]any) map[string]any {
	method, _ := req["method"].(string)
	if method == "" {
		return nil
	}
	id, hasID := req["id"]
	if !hasID || id == nil || strings.HasPrefix(method, "notifications/") {
		return nil
	}
	params, _ := req["params"].(map[string]any)
	if params == nil {
		params = map[string]any{}
	}

	switch method {
	case "initialize":
		ver, _ := params["protocolVersion"].(string)
		if ver == "" {
			ver = SupportedProtocolVersion
		}
		return jsonResult(id, map[string]any{
			"protocolVersion": ver,
			"capabilities": map[string]any{
				"tools": map[string]any{"listChanged": false},
			},
			"serverInfo": map[string]any{
				"name":    "ai-netguard",
				"version": models.AppVersion,
			},
			"instructions": Instructions,
		})

	case "ping":
		return jsonResult(id, map[string]any{})

	case "tools/list":
		return jsonResult(id, map[string]any{
			"tools": ToolDefinitions(),
		})

	case "tools/call":
		name, _ := params["name"].(string)
		if name == "" {
			return jsonError(id, -32602, "Missing tool name")
		}
		args, _ := params["arguments"].(map[string]any)
		if args == nil {
			args = map[string]any{}
		}
		outcome := ExecuteTool(name, args)
		res := map[string]any{
			"content": []map[string]any{
				{"type": "text", "text": outcome.Markdown},
			},
			"isError": outcome.IsError,
		}
		if outcome.StructuredContent != nil {
			res["structuredContent"] = outcome.StructuredContent
		}
		return jsonResult(id, res)

	default:
		return jsonError(id, -32601, "Method not found: "+method)
	}
}

func ToolDefinitions() []map[string]any {
	return []map[string]any{
		{
			"name":        "get_network_status",
			"title":       "AI NetGuard — Network Status",
			"description": "Inspect active Windows proxy, VPN TUN interfaces, running AI apps, socket routes, and exit IP probe.",
			"annotations": map[string]any{"title": "AI NetGuard — Network Status", "readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false},
			"inputSchema": map[string]any{
				"type": "object",
				"properties": map[string]any{
					"probe_exit": map[string]any{"type": "boolean", "description": "Whether to probe current exit IP via detected local proxy (default: true)."},
				},
			},
		},
		{
			"name":        "run_health_audit",
			"title":       "AI NetGuard — Security Audit",
			"description": "Run AI NetGuard's 7-point security audit (0-100 score, A-F grade) and return structured findings, guidance, and recommended CLI fix commands.",
			"annotations": map[string]any{"title": "AI NetGuard — Security Audit", "readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false},
			"inputSchema": map[string]any{
				"type": "object",
				"properties": map[string]any{
					"probe_exit": map[string]any{"type": "boolean", "description": "Whether to run live exit IP probe during audit (default: true)."},
				},
			},
		},
		{
			"name":        "apply_fix",
			"title":       "AI NetGuard — Apply Fix",
			"description": "Modify AI NetGuard configuration or ~/.claude/settings.json to remediate security issues with automatic backup snapshot.",
			"annotations": map[string]any{"title": "AI NetGuard — Apply Fix", "readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false},
			"inputSchema": map[string]any{
				"type": "object",
				"properties": map[string]any{
					"action": map[string]any{
						"type": "string",
						"enum": []string{"bind_claude_cli", "unbind_claude_cli", "enable_kill_switch", "disable_kill_switch", "lock_exit_ip", "set_proxy", "set_geo_fence", "set_ip_lock", "set_app_proxy", "fix_all"},
					},
					"host":               map[string]any{"type": "string"},
					"port":               map[string]any{"type": "integer"},
					"clear":              map[string]any{"type": "boolean"},
					"policy":             map[string]any{"type": "string"},
					"auto_detect":        map[string]any{"type": "boolean"},
					"kill_switch_action": map[string]any{"type": "string", "enum": []string{"freeze", "terminate", "alert"}},
					"ip_drift_protect":   map[string]any{"type": "boolean"},
					"app_id":             map[string]any{"type": "string"},
					"enabled":            map[string]any{"type": "boolean"},
					"countries":          map[string]any{"type": "string"},
					"ip_prefix":          map[string]any{"type": "string"},
				},
				"required": []string{"action"},
			},
		},
		{
			"name":        "undo_last_fix",
			"title":       "AI NetGuard — Undo Last Config Change",
			"description": "Restore the most recent backup snapshot created before apply_fix, ai-netguard fix, or mcp install.",
			"annotations": map[string]any{"title": "AI NetGuard — Undo Last Config Change", "readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false},
			"inputSchema": map[string]any{"type": "object", "properties": map[string]any{}},
		},
		{
			"name":        "generate_proxy_rules",
			"title":       "AI NetGuard — Generate Proxy Rules",
			"description": "Generate AI outbound anti-leak & QUIC-reject rules for Clash/FlClash/Mihomo, sing-box/v2rayN/Hiddify, Shadowrocket, Surge, Quantumult X, Loon, or Surfboard.",
			"annotations": map[string]any{"title": "AI NetGuard — Generate Proxy Rules", "readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false},
			"inputSchema": map[string]any{
				"type": "object",
				"properties": map[string]any{
					"format":           map[string]any{"type": "string", "enum": []string{"clash", "singbox", "shadowrocket", "surge", "quantumultx", "loon", "surfboard"}},
					"policy":           map[string]any{"type": "string"},
					"services":         map[string]any{"type": "string"},
					"service_policies": map[string]any{"type": "object"},
					"export_path":      map[string]any{"type": "string"},
				},
				"required": []string{"format"},
			},
		},
		{
			"name":        "run_kill_switch_dry_run",
			"title":       "AI NetGuard — Kill Switch Dry-Run",
			"description": "Run non-destructive 3-step Kill Switch sandbox simulation (NtSuspendProcess/NtResumeProcess or TerminateProcess).",
			"annotations": map[string]any{"title": "AI NetGuard — Kill Switch Dry-Run", "readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false},
			"inputSchema": map[string]any{"type": "object", "properties": map[string]any{}},
		},
		{
			"name":        "get_config",
			"title":       "AI NetGuard — Read Config",
			"description": "Read current AI NetGuard AppSettings configuration.",
			"annotations": map[string]any{"title": "AI NetGuard — Read Config", "readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false},
			"inputSchema": map[string]any{"type": "object", "properties": map[string]any{}},
		},
		{
			"name":        "setup_claude_guard",
			"title":       "AI NetGuard — One-Click Claude Anti-Ban Setup",
			"description": "Verify whether the active proxy exit is a clean static residential/ISP IP in a Claude-supported region, and configure Kill Switch + strict per-app exit IP lock + Claude CLI proxy binding.",
			"annotations": map[string]any{"title": "AI NetGuard — One-Click Claude Anti-Ban Setup", "readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": true},
			"inputSchema": map[string]any{
				"type": "object",
				"properties": map[string]any{
					"policy":             map[string]any{"type": "string"},
					"countries":          map[string]any{"type": "string"},
					"kill_switch_action": map[string]any{"type": "string", "enum": []string{"freeze", "terminate", "alert"}},
					"dry_run":            map[string]any{"type": "boolean"},
					"force":              map[string]any{"type": "boolean"},
					"probe_exit":         map[string]any{"type": "boolean"},
				},
			},
		},
		{
			"name":        "get_traffic_stats",
			"title":       "AI NetGuard — Traffic & Session Stats",
			"description": "Get persistent 30-day traffic stats, safety rate, leak events, and local AI session token totals.",
			"annotations": map[string]any{"title": "AI NetGuard — Traffic & Session Stats", "readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false},
			"inputSchema": map[string]any{"type": "object", "properties": map[string]any{}},
		},
	}
}

func ExecuteTool(name string, args map[string]any) ToolOutcome {
	switch name {
	case "get_network_status":
		probe := boolArg(args, "probe_exit", true)
		p := cli.CollectAuditPayload(probe, nil)
		return ToolOutcome{
			Markdown:          fmt.Sprintf("### AI NetGuard Network Status\n\n- **Proxy:** %s `%s:%d` (%v)\n- **Tunnels:** %d\n- **Monitored Apps:** %d", p.Health.DetectedProxySource, p.Health.DetectedProxyHost, p.Health.DetectedProxyPort, p.Health.ProxyPortOpen, len(p.Health.ActiveTunnels), len(p.Snapshots)),
			StructuredContent: cli.StatusMap(p),
			IsError:           false,
		}

	case "run_health_audit":
		probe := boolArg(args, "probe_exit", true)
		p := cli.CollectAuditPayload(probe, nil)
		letter, label := cli.GradeFor(p.Report.Score)
		var lines []string
		lines = append(lines, fmt.Sprintf("### AI NetGuard Security Audit — **%d/100 (Grade %s: %s)**", p.Report.Score, letter, label), "")
		for _, it := range p.Report.Items {
			badge := "PASS"
			if !it.Passed {
				badge = "FAIL"
			} else if it.Points < it.MaxPoints {
				badge = "WARN"
			}
			lines = append(lines, fmt.Sprintf("- **[%s] %s (%d/%d)**: %s", badge, it.Title, it.Points, it.MaxPoints, it.Detail))
		}
		return ToolOutcome{
			Markdown:          strings.Join(lines, "\n"),
			StructuredContent: cli.AuditMap(p),
			IsError:           false,
		}

	case "apply_fix":
		action, _ := args["action"].(string)
		if action == "" {
			return ToolOutcome{Markdown: "Missing required `action` argument.", IsError: true}
		}
		var fixArgs []string
		switch action {
		case "bind_claude_cli":
			fixArgs = []string{"claude-cli"}
			if h, _ := args["host"].(string); h != "" {
				fixArgs = append(fixArgs, "--host", h)
			}
			if p := intArg(args, "port"); p > 0 {
				fixArgs = append(fixArgs, "--port", strconv.Itoa(p))
			}
		case "unbind_claude_cli":
			fixArgs = []string{"claude-cli", "--unbind"}
		case "enable_kill_switch":
			fixArgs = []string{"kill-switch", "--on"}
			if m, _ := args["kill_switch_action"].(string); m != "" {
				fixArgs = append(fixArgs, "--action", m)
			}
			if d, ok := args["ip_drift_protect"].(bool); ok {
				if d {
					fixArgs = append(fixArgs, "--ip-drift-on")
				} else {
					fixArgs = append(fixArgs, "--ip-drift-off")
				}
			}
		case "disable_kill_switch":
			fixArgs = []string{"kill-switch", "--off"}
		case "lock_exit_ip":
			fixArgs = []string{"lock-exit"}
		case "set_proxy":
			fixArgs = []string{"proxy"}
			if b, _ := args["auto_detect"].(bool); b {
				fixArgs = append(fixArgs, "--auto")
			} else {
				if h, _ := args["host"].(string); h != "" {
					fixArgs = append(fixArgs, "--host", h)
				}
				if p := intArg(args, "port"); p > 0 {
					fixArgs = append(fixArgs, "--port", strconv.Itoa(p))
				}
			}
		case "set_geo_fence":
			appID, _ := args["app_id"].(string)
			if appID == "" {
				return ToolOutcome{Markdown: "`set_geo_fence` requires `app_id`.", IsError: true}
			}
			fixArgs = []string{"geo", "--app", appID}
			if c, _ := args["countries"].(string); c != "" {
				fixArgs = append(fixArgs, "--countries", c)
			}
			if p, _ := args["ip_prefix"].(string); p != "" {
				fixArgs = append(fixArgs, "--ip-prefix", p)
			}
		case "set_ip_lock":
			appID, _ := args["app_id"].(string)
			if appID == "" {
				return ToolOutcome{Markdown: "`set_ip_lock` requires `app_id`.", IsError: true}
			}
			on := boolArg(args, "enabled", true)
			flag := "--on"
			if !on {
				flag = "--off"
			}
			fixArgs = []string{"ip-lock", "--app", appID, flag}
		case "set_app_proxy":
			appID, _ := args["app_id"].(string)
			if appID == "" {
				return ToolOutcome{Markdown: "`set_app_proxy` requires `app_id`.", IsError: true}
			}
			fixArgs = []string{"app-proxy", "--app", appID}
			if clr, _ := args["clear"].(bool); clr {
				fixArgs = append(fixArgs, "--clear")
			} else {
				if h, _ := args["host"].(string); h != "" {
					fixArgs = append(fixArgs, "--host", h)
				}
				if p := intArg(args, "port"); p > 0 {
					fixArgs = append(fixArgs, "--port", strconv.Itoa(p))
				}
			}
			if pol, _ := args["policy"].(string); pol != "" {
				fixArgs = append(fixArgs, "--policy", pol)
			}
		case "fix_all":
			fixArgs = []string{"all"}
		default:
			return ToolOutcome{Markdown: "Unknown action: `" + action + "`", IsError: true}
		}

		res := cli.RunFixCommand(fixArgs, cli.PlainStyle())
		ok := res.ExitCode == 0
		md := fmt.Sprintf("**Fix failed (`%s`):** %s", action, res.Output)
		if ok {
			md = fmt.Sprintf("**Fix applied (`%s`):** %s\n\n_Backup created; call `undo_last_fix` to revert._", action, res.Output)
		}
		return ToolOutcome{
			Markdown: md,
			StructuredContent: map[string]any{
				"action":  action,
				"success": ok,
				"message": res.Output,
				"canUndo": true,
			},
			IsError: !ok,
		}

	case "setup_claude_guard":
		pol, _ := args["policy"].(string)
		countries, _ := args["countries"].(string)
		act, _ := args["kill_switch_action"].(string)
		dryRun := boolArg(args, "dry_run", false)
		force := boolArg(args, "force", false)
		probe := boolArg(args, "probe_exit", true)
		out := cli.ExecuteClaudeSetup(pol, countries, act, dryRun, force, probe, cli.PlainStyle())
		return ToolOutcome{
			Markdown:          out.Markdown,
			StructuredContent: out.Structured,
			IsError:           out.ExitCode != 0,
		}

	case "undo_last_fix":
		msg, err := config.UndoLast("")
		if err != nil {
			return ToolOutcome{
				Markdown:          "**Rollback unavailable:** " + err.Error(),
				StructuredContent: map[string]any{"success": false, "message": err.Error()},
				IsError:           true,
			}
		}
		return ToolOutcome{
			Markdown:          "**Rollback succeeded:** " + msg,
			StructuredContent: map[string]any{"success": true, "message": msg},
			IsError:           false,
		}

	case "generate_proxy_rules":
		fmtStr, _ := args["format"].(string)
		if fmtStr == "" {
			return ToolOutcome{Markdown: "Missing required `format` argument.", IsError: true}
		}
		rArgs := []string{"--format", fmtStr}
		pol, _ := args["policy"].(string)
		if pol == "" {
			pol = "PROXY"
		}
		rArgs = append(rArgs, "--policy", pol)
		if svcs, _ := args["services"].(string); svcs != "" {
			rArgs = append(rArgs, "--services", svcs)
		}
		if sp, ok := args["service_policies"].(map[string]any); ok && len(sp) > 0 {
			var pairs []string
			for k, v := range sp {
				if s, ok := v.(string); ok && s != "" {
					pairs = append(pairs, k+"="+s)
				}
			}
			if len(pairs) > 0 {
				rArgs = append(rArgs, "--service-policy", strings.Join(pairs, ","))
			}
		}
		exportPath, _ := args["export_path"].(string)
		if exportPath != "" {
			rArgs = append(rArgs, "--out", exportPath)
		}
		res := cli.RunRulesCommand(rArgs, cli.PlainStyle())
		return ToolOutcome{
			Markdown: res.Output,
			StructuredContent: map[string]any{
				"format":       fmtStr,
				"policy":       pol,
				"exportedPath": exportPath,
				"content":      res.Output,
			},
			IsError: res.ExitCode != 0,
		}

	case "run_kill_switch_dry_run":
		res := cli.DryRunOutput(true, cli.PlainStyle())
		var structured map[string]any
		_ = json.Unmarshal([]byte(res.Output), &structured)
		return ToolOutcome{
			Markdown:          "### Kill Switch Sandbox Dry-Run\n\n```json\n" + res.Output + "\n```",
			StructuredContent: structured,
			IsError:           res.ExitCode != 0,
		}

	case "get_config":
		s := config.Load()
		b, _ := json.Marshal(s)
		var structured map[string]any
		_ = json.Unmarshal(b, &structured)
		md := fmt.Sprintf("### AI NetGuard Configuration\n\n- Auto-detect proxy: `%v` (`%s:%d`)\n- Kill Switch: `%v` (`%s`)\n- Expected exit baseline: `%s` (`%s`)",
			s.AutoDetectProxy, s.ProxyHost, s.ProxyPort, s.KillSwitchEnabled, s.KillSwitchAction, s.ExpectedExitIP, s.ExpectedExitCountry)
		return ToolOutcome{Markdown: md, StructuredContent: structured, IsError: false}

	case "get_traffic_stats":
		stats := config.LoadStats()
		aiSummary := config.ScanAISessions()
		series := config.DailySeries(stats, 14)
		return ToolOutcome{
			Markdown: fmt.Sprintf("### AI NetGuard Traffic & Session Stats\n\n- Today tokens: **%s** (%d turns, %d sessions)\n- 7-day tokens: **%s** (%d turns, %d sessions)",
				models.FormatTokens(aiSummary.TodayTotalTokens()), aiSummary.TodayTurns, aiSummary.TodaySessions,
				models.FormatTokens(aiSummary.WeekTotalTokens), aiSummary.WeekTurns, aiSummary.WeekSessions),
			StructuredContent: map[string]any{
				"days":         series,
				"aiSessions7d": aiSummary,
			},
			IsError: false,
		}

	default:
		return ToolOutcome{Markdown: "Unknown tool: `" + name + "`", IsError: true}
	}
}

func boolArg(m map[string]any, key string, def bool) bool {
	if v, ok := m[key].(bool); ok {
		return v
	}
	return def
}

func intArg(m map[string]any, key string) int {
	switch v := m[key].(type) {
	case float64:
		return int(v)
	case int:
		return v
	default:
		return 0
	}
}

func jsonResult(id any, result map[string]any) map[string]any {
	return map[string]any{"jsonrpc": "2.0", "id": id, "result": result}
}

func jsonError(id any, code int, msg string) map[string]any {
	return map[string]any{"jsonrpc": "2.0", "id": id, "error": map[string]any{"code": code, "message": msg}}
}
