import Darwin
import Foundation

enum MCPServer {
    static let supportedProtocolVersion = "2025-03-26"

    static let instructions =
        "AI NetGuard monitors local AI client egress, proxy/VPN tunnels, and Kill Switch protection on macOS. " +
        "For first-time Claude onboarding, call setup_claude_guard(dry_run: true) first to verify whether the current exit IP is a clean static residential/ISP IP in a supported region, confirm the node name and per-app split requirements with the user, then apply setup_claude_guard(dry_run: false). " +
        "To add or route any custom app (e.g. Google Chrome -> US-Node), call manage_app(action: \"route\", app: ..., policy: ..., countries: ...) and then generate_proxy_rules(include_custom_apps: true) in one workflow. " +
        "Set probe_exit: false on get_network_status or run_health_audit for instant local socket inspection without outbound probe latency. " +
        "Mutating calls via apply_fix or setup_claude_guard automatically snapshot previous configs under ~/Library/Application Support/AINetGuard/backups/ and hot-reload the running menu bar app within 3 seconds; " +
        "call undo_last_fix at any time to revert the most recent configuration change."

    static func runStdioLoop() {
        let stdinHandle = FileHandle.standardInput
        var buffer = Data()

        while true {
            let chunk = stdinHandle.availableData
            if chunk.isEmpty {
                break
            }
            buffer.append(chunk)

            while let messageData = extractNextMessage(from: &buffer) {
                guard let obj = try? JSONSerialization.jsonObject(with: messageData) as? [String: Any] else {
                    continue
                }
                if let response = handleMessage(obj) {
                    writeJSONLine(response)
                }
            }
        }
    }

    static func handleMessage(_ request: [String: Any]) -> [String: Any]? {
        guard let method = request["method"] as? String else {
            return nil
        }
        let id = request["id"]
        let params = request["params"] as? [String: Any] ?? [:]

        // Notifications have no id and expect no reply.
        if id == nil || method.hasPrefix("notifications/") {
            return nil
        }

        let safeID = id!

        switch method {
        case "initialize":
            let clientVersion = params["protocolVersion"] as? String ?? supportedProtocolVersion
            let versionToUse = clientVersion.isEmpty ? supportedProtocolVersion : clientVersion
            return jsonResult(
                id: safeID,
                result: [
                    "protocolVersion": versionToUse,
                    "capabilities": [
                        "tools": ["listChanged": false]
                    ],
                    "serverInfo": [
                        "name": "ai-netguard",
                        "version": CLIRunner.version
                    ],
                    "instructions": instructions
                ]
            )

        case "ping":
            return jsonResult(id: safeID, result: [:])

        case "tools/list":
            return jsonResult(id: safeID, result: ["tools": toolDefinitions()])

        case "tools/call":
            guard let name = params["name"] as? String else {
                return jsonError(id: safeID, code: -32602, message: "Missing tool name")
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            let outcome = executeTool(name: name, arguments: args)
            var resultObj: [String: Any] = [
                "content": [
                    ["type": "text", "text": outcome.markdown]
                ],
                "isError": outcome.isError
            ]
            if let structured = outcome.structuredContent, JSONSerialization.isValidJSONObject(structured) {
                resultObj["structuredContent"] = structured
            }
            return jsonResult(id: safeID, result: resultObj)

        default:
            return jsonError(id: safeID, code: -32601, message: "Method not found: \(method)")
        }
    }

    static func toolDefinitions() -> [[String: Any]] {
        [
            [
                "name": "get_network_status",
                "title": "AI NetGuard — Network Status",
                "description": "Inspect active macOS proxy, VPN TUN interfaces, running AI apps, socket routes, and exit IP probe.",
                "annotations": [
                    "title": "AI NetGuard — Network Status",
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                ],
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "probe_exit": [
                            "type": "boolean",
                            "description": "Whether to probe current exit IP via detected local proxy (default: true; set false for instant socket-only check)."
                        ]
                    ]
                ]
            ],
            [
                "name": "run_health_audit",
                "title": "AI NetGuard — Security Audit",
                "description": "Run AI NetGuard's 6-point security audit (0-100 score, A-F grade) and return structured findings, guidance, and recommended CLI fix commands.",
                "annotations": [
                    "title": "AI NetGuard — Security Audit",
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                ],
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "probe_exit": [
                            "type": "boolean",
                            "description": "Whether to run live exit IP probe during audit (default: true)."
                        ]
                    ]
                ]
            ],
            [
                "name": "apply_fix",
                "title": "AI NetGuard — Apply Fix",
                "description": "Modify AI NetGuard configuration or ~/.claude/settings.json to remediate security issues. Automatically creates a backup snapshot (reversible via undo_last_fix) and hot-reloads the menu bar app within 3 seconds.",
                "annotations": [
                    "title": "AI NetGuard — Apply Fix",
                    "readOnlyHint": false,
                    "destructiveHint": false,
                    "idempotentHint": false,
                    "openWorldHint": false
                ],
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": [
                            "type": "string",
                            "enum": [
                                "bind_claude_cli",
                                "unbind_claude_cli",
                                "enable_kill_switch",
                                "disable_kill_switch",
                                "lock_exit_ip",
                                "set_proxy",
                                "set_geo_fence",
                                "set_ip_lock",
                                "set_app_proxy",
                                "fix_all"
                            ],
                            "description": "Remediation action to perform."
                        ],
                        "host": ["type": "string", "description": "Proxy host (optional, defaults to detected proxy host)."],
                        "port": ["type": "integer", "description": "Proxy port (optional, defaults to detected proxy port)."],
                        "clear": ["type": "boolean", "description": "For set_app_proxy: clear custom proxy and revert to global proxy."],
                        "policy": ["type": "string", "description": "For set_app_proxy: optional custom rule policy name for this app."],
                        "auto_detect": ["type": "boolean", "description": "For set_proxy: enable automatic system/port proxy detection."],
                        "kill_switch_action": [
                            "type": "string",
                            "enum": ["freeze", "terminate", "alert"],
                            "description": "Kill switch reaction mode when leak is detected."
                        ],
                        "ip_drift_protect": ["type": "boolean", "description": "For enable_kill_switch: also trigger Kill Switch when exit IP changes within same country."],
                        "app_id": ["type": "string", "description": "For set_geo_fence / set_ip_lock / set_app_proxy: app id or name (e.g. claude, cursor)."],
                        "enabled": ["type": "boolean", "description": "For set_ip_lock: enable or disable per-app strict exit IP lock."],
                        "countries": ["type": "string", "description": "Allowed or blocked ISO country codes, e.g. 'JP' or '!CN,!HK'."],
                        "ip_prefix": ["type": "string", "description": "Required exit IP prefix, e.g. '198.51.100.'."]
                    ],
                    "required": ["action"]
                ]
            ],
            [
                "name": "undo_last_fix",
                "title": "AI NetGuard — Undo Last Config Change",
                "description": "Restore the most recent backup snapshot created before apply_fix, ai-netguard fix, or mcp install.",
                "annotations": [
                    "title": "AI NetGuard — Undo Last Config Change",
                    "readOnlyHint": false,
                    "destructiveHint": false,
                    "idempotentHint": false,
                    "openWorldHint": false
                ],
                "inputSchema": [
                    "type": "object",
                    "properties": [:]
                ]
            ],
            [
                "name": "generate_proxy_rules",
                "title": "AI NetGuard — Generate Proxy Rules",
                "description": "Generate AI outbound anti-leak & QUIC-reject rules for Shadowrocket, Clash/FlClash/Stash, Surge, Quantumult X, Loon, Surfboard, or sing-box/V2Ray, and optionally save to a file.",
                "annotations": [
                    "title": "AI NetGuard — Generate Proxy Rules",
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                ],
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "format": [
                            "type": "string",
                            "enum": ["shadowrocket", "clash", "surge", "quantumultx", "loon", "surfboard", "singbox"]
                        ],
                        "policy": ["type": "string", "description": "Default proxy node or policy group name (default: PROXY)."],
                        "services": [
                            "type": "string",
                            "description": "Comma-separated services: claude,openai,cursor,grok,gemini."
                        ],
                        "service_policies": [
                            "type": "object",
                            "description": "Optional per-service policy overrides, e.g. {\"claude\":\"JP-ISP\",\"gemini\":\"US-Node\"}."
                        ],
                        "include_custom_apps": [
                            "type": "boolean",
                            "description": "Whether to automatically include enabled custom monitored apps that have custom_policy or custom_rule_domains configured (default: true)."
                        ],
                        "export_path": ["type": "string", "description": "Optional file path to save generated rules."]
                    ],
                    "required": ["format"]
                ]
            ],
            [
                "name": "manage_app",
                "title": "AI NetGuard — Add or Route Any App",
                "description": "One-shot tool for AI agents to list, add/update, or remove ANY monitored app (e.g. Google Chrome, Notion, Gemini CLI) with dedicated node policy, country geo-fence, rule domains, optional proxy port, and Kill Switch. Automatically finds matching .app bundles in /Applications, seeds common domains, creates a backup (reversible via undo_last_fix), and hot-reloads the menu bar app within 3 seconds.",
                "annotations": [
                    "title": "AI NetGuard — Add or Route Any App",
                    "readOnlyHint": false,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                ],
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": [
                            "type": "string",
                            "enum": ["list", "route", "remove"],
                            "description": "list: return all monitored apps; route: add or update app routing/geo-fence/Kill Switch in one step; remove: remove a non-Claude app."
                        ],
                        "app": ["type": "string", "description": "App name, bundle path, or id (e.g. 'Google Chrome', 'Perplexity', 'gemini'). Required for route/remove."],
                        "policy": ["type": "string", "description": "Proxy node or policy group name for this app (e.g. 'US-Node')."],
                        "countries": ["type": "string", "description": "Allowed or blocked ISO country code(s), e.g. 'US' or '!CN'."],
                        "domains": ["type": "string", "description": "Comma-separated domain suffixes for proxy rules (auto-populated for common apps if omitted)."],
                        "pattern": ["type": "string", "description": "Optional comma-separated process keywords for CLI/background apps."],
                        "bundle_path": ["type": "string", "description": "Optional explicit .app bundle path."],
                        "host": ["type": "string", "description": "Optional dedicated proxy host (default: 127.0.0.1 when port > 0)."],
                        "port": ["type": "integer", "description": "Optional dedicated local proxy port (>0 to bind separate port; 0 to follow global proxy)."],
                        "ip_lock": ["type": "boolean", "description": "Freeze on same-country exit IP change (default false for non-Claude apps)."],
                        "kill_switch": ["type": "boolean", "description": "Protect this app with Kill Switch (default true when adding/routing)."],
                        "verify": ["type": "boolean", "description": "If true, immediately probes the live exit country/IP via the proxy port to confirm rules actually took effect."]
                    ],
                    "required": ["action"]
                ]
            ],
            [
                "name": "verify_route",
                "title": "AI NetGuard — Verify Live Proxy/App Exit",
                "description": "Verify whether proxy/client rules actually route traffic to the expected country (catches un-reloaded client memory caches and node-name vs actual-geo mismatches).",
                "annotations": [
                    "title": "AI NetGuard — Verify Live Proxy/App Exit",
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": true
                ],
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "app": ["type": "string", "description": "Optional app name or id to verify (uses its probeURL and expectedCountries)."],
                        "url": ["type": "string", "description": "Optional probe URL inside the target rule (e.g. https://www.youtube.com/ or https://speed.cloudflare.com/cdn-cgi/trace)."],
                        "countries": ["type": "string", "description": "Expected ISO country code(s), e.g. 'US'."],
                        "host": ["type": "string", "description": "Optional proxy host."],
                        "port": ["type": "integer", "description": "Optional proxy port."]
                    ]
                ]
            ],
            [
                "name": "list_proxy_nodes",
                "title": "AI NetGuard — Probe Local Proxy Nodes",
                "description": "Inspect active proxy port exit IP/country and Clash/Mihomo controller selector groups. Warns that node display names do not guarantee real exit geography.",
                "annotations": [
                    "title": "AI NetGuard — Probe Local Proxy Nodes",
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": true
                ],
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "probe": ["type": "boolean", "description": "Whether to probe ISP/ASN details via ipwho.is (default: true)."],
                        "port": ["type": "integer", "description": "Optional specific local proxy port to probe."]
                    ]
                ]
            ],
            [
                "name": "run_kill_switch_dry_run",
                "title": "AI NetGuard — Kill Switch Dry-Run",
                "description": "Run non-destructive 3-step Kill Switch sandbox simulation (/bin/sleep + SIGSTOP/SIGCONT or SIGTERM).",
                "annotations": [
                    "title": "AI NetGuard — Kill Switch Dry-Run",
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                ],
                "inputSchema": [
                    "type": "object",
                    "properties": [:]
                ]
            ],
            [
                "name": "get_config",
                "title": "AI NetGuard — Read Config",
                "description": "Read current AI NetGuard AppSettings configuration.",
                "annotations": [
                    "title": "AI NetGuard — Read Config",
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                ],
                "inputSchema": [
                    "type": "object",
                    "properties": [:]
                ]
            ],
            [
                "name": "setup_claude_guard",
                "title": "AI NetGuard — One-Click Claude Anti-Ban Setup",
                "description": "Verify whether the active proxy exit is a clean static residential/ISP IP in a Claude-supported region, and configure Kill Switch + strict per-app exit IP lock + Claude CLI proxy binding with automatic backup.",
                "annotations": [
                    "title": "AI NetGuard — One-Click Claude Anti-Ban Setup",
                    "readOnlyHint": false,
                    "destructiveHint": false,
                    "idempotentHint": false,
                    "openWorldHint": true
                ],
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "policy": ["type": "string", "description": "Proxy node or policy group name used for Claude (e.g. 'PROXY' or 'JP-ISP')."],
                        "countries": ["type": "string", "description": "Allowed ISO country code(s) for Claude (default: detected country or 'JP')."],
                        "kill_switch_action": [
                            "type": "string",
                            "enum": ["freeze", "terminate", "alert"],
                            "description": "Reaction mode when leak or IP drift happens (default: freeze)."
                        ],
                        "dry_run": ["type": "boolean", "description": "If true, inspect exit ISP quality and preview planned actions without writing files."],
                        "force": ["type": "boolean", "description": "If true, apply baseline lock even if region check warns."],
                        "probe_exit": ["type": "boolean", "description": "Whether to probe live exit IP & ISP ASN quality (default: true)."]
                    ]
                ]
            ],
            [
                "name": "get_traffic_stats",
                "title": "AI NetGuard — Traffic & Session Stats",
                "description": "Get persistent 30-day traffic stats, safety rate, leak events, and local AI session token totals.",
                "annotations": [
                    "title": "AI NetGuard — Traffic & Session Stats",
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                ],
                "inputSchema": [
                    "type": "object",
                    "properties": [:]
                ]
            ]
        ]
    }

    private struct ToolOutcome {
        let markdown: String
        let structuredContent: [String: Any]?
        let isError: Bool
    }

    private static func executeTool(name: String, arguments: [String: Any]) -> ToolOutcome {
        switch name {
        case "get_network_status":
            let probe = (arguments["probe_exit"] as? Bool) ?? true
            let payload = CLIRunner.collectAuditPayload(probeExit: probe)
            let jsonText = CLIRunner.statusJSON(payload: payload)
            let md = formatStatusMarkdown(payload: payload)
            return ToolOutcome(
                markdown: md,
                structuredContent: decodeJSONObject(jsonText),
                isError: false
            )

        case "run_health_audit":
            let probe = (arguments["probe_exit"] as? Bool) ?? true
            let payload = CLIRunner.collectAuditPayload(probeExit: probe)
            let jsonText = CLIRunner.auditJSON(payload: payload)
            let md = formatAuditMarkdown(payload: payload)
            return ToolOutcome(
                markdown: md,
                structuredContent: decodeJSONObject(jsonText),
                isError: false
            )

        case "apply_fix":
            guard let action = arguments["action"] as? String else {
                return ToolOutcome(markdown: "Missing required `action` argument.", structuredContent: nil, isError: true)
            }
            var args: [String] = []
            switch action {
            case "bind_claude_cli":
                args = ["claude-cli"]
                if let h = arguments["host"] as? String, !h.isEmpty { args += ["--host", h] }
                if let p = arguments["port"] as? Int, p > 0 { args += ["--port", "\(p)"] }
            case "unbind_claude_cli":
                args = ["claude-cli", "--unbind"]
            case "enable_kill_switch":
                args = ["kill-switch", "--on"]
                if let m = arguments["kill_switch_action"] as? String { args += ["--action", m] }
                if let drift = arguments["ip_drift_protect"] as? Bool {
                    args.append(drift ? "--ip-drift-on" : "--ip-drift-off")
                }
            case "disable_kill_switch":
                args = ["kill-switch", "--off"]
            case "lock_exit_ip":
                args = ["lock-exit"]
            case "set_proxy":
                args = ["proxy"]
                if (arguments["auto_detect"] as? Bool) == true {
                    args.append("--auto")
                } else {
                    if let h = arguments["host"] as? String, !h.isEmpty { args += ["--host", h] }
                    if let p = arguments["port"] as? Int, p > 0 { args += ["--port", "\(p)"] }
                }
            case "set_geo_fence":
                guard let appId = arguments["app_id"] as? String, !appId.isEmpty else {
                    return ToolOutcome(markdown: "`set_geo_fence` requires `app_id`.", structuredContent: nil, isError: true)
                }
                args = ["geo", "--app", appId]
                if let c = arguments["countries"] as? String { args += ["--countries", c] }
                if let p = arguments["ip_prefix"] as? String { args += ["--ip-prefix", p] }
            case "set_ip_lock":
                guard let appId = arguments["app_id"] as? String, !appId.isEmpty else {
                    return ToolOutcome(markdown: "`set_ip_lock` requires `app_id`.", structuredContent: nil, isError: true)
                }
                let on = (arguments["enabled"] as? Bool) ?? true
                args = ["ip-lock", "--app", appId, on ? "--on" : "--off"]
            case "set_app_proxy":
                guard let appId = arguments["app_id"] as? String, !appId.isEmpty else {
                    return ToolOutcome(markdown: "`set_app_proxy` requires `app_id`.", structuredContent: nil, isError: true)
                }
                args = ["app-proxy", "--app", appId]
                if (arguments["clear"] as? Bool) == true {
                    args.append("--clear")
                } else {
                    if let h = arguments["host"] as? String, !h.isEmpty { args += ["--host", h] }
                    if let p = arguments["port"] as? Int, p > 0 { args += ["--port", "\(p)"] }
                }
                if let pol = arguments["policy"] as? String, !pol.isEmpty {
                    args += ["--policy", pol]
                }
            case "fix_all":
                args = ["all"]
            default:
                return ToolOutcome(markdown: "Unknown action: `\(action)`", structuredContent: nil, isError: true)
            }
            let res = CLIRunner.runFixCommand(args: args)
            let ok = res.exitCode == 0
            let structured: [String: Any] = [
                "action": action,
                "success": ok,
                "message": res.output,
                "canUndo": true
            ]
            return ToolOutcome(
                markdown: ok ? "**Fix applied (`\(action)`):** \(res.output)\n\n_Backup created; call `undo_last_fix` to revert._" : "**Fix failed (`\(action)`):** \(res.output)",
                structuredContent: structured,
                isError: !ok
            )

        case "setup_claude_guard":
            let dryRun = (arguments["dry_run"] as? Bool) ?? false
            let force = (arguments["force"] as? Bool) ?? false
            let probeExit = (arguments["probe_exit"] as? Bool) ?? true
            let policy = arguments["policy"] as? String
            let countries = arguments["countries"] as? String
            let action = arguments["kill_switch_action"] as? String
            let outcome = CLIRunner.executeClaudeSetup(
                policy: policy,
                countries: countries,
                killSwitchAction: action,
                dryRun: dryRun,
                force: force,
                probeExit: probeExit,
                style: .plain()
            )
            return ToolOutcome(
                markdown: outcome.markdown,
                structuredContent: outcome.structured,
                isError: outcome.exitCode != 0
            )

        case "undo_last_fix":
            switch ConfigBackup.undoLast() {
            case .success(let msg):
                return ToolOutcome(
                    markdown: "**Rollback succeeded:** \(msg)",
                    structuredContent: ["success": true, "message": msg],
                    isError: false
                )
            case .failure(let err):
                return ToolOutcome(
                    markdown: "**Rollback unavailable:** \(err.localizedDescription)",
                    structuredContent: ["success": false, "message": err.localizedDescription],
                    isError: true
                )
            }

        case "generate_proxy_rules":
            guard let fmt = arguments["format"] as? String else {
                return ToolOutcome(markdown: "Missing required `format` argument.", structuredContent: nil, isError: true)
            }
            var args = ["--format", fmt]
            let policy = arguments["policy"] as? String ?? "PROXY"
            if !policy.isEmpty { args += ["--policy", policy] }
            if let services = arguments["services"] as? String, !services.isEmpty {
                args += ["--services", services]
            }
            if let sp = arguments["service_policies"] as? [String: Any], !sp.isEmpty {
                let pairs = sp.compactMap { (k, v) -> String? in
                    guard let s = v as? String, !s.isEmpty else { return nil }
                    return "\(k)=\(s)"
                }
                if !pairs.isEmpty {
                    args += ["--service-policy", pairs.joined(separator: ",")]
                }
            }
            let exportPath = arguments["export_path"] as? String
            if let out = exportPath, !out.isEmpty {
                args += ["--out", out]
            }
            if (arguments["include_custom_apps"] as? Bool) ?? true {
                args.append("--include-apps")
            }
            let res = CLIRunner.runRulesCommand(args: args)
            let structured: [String: Any] = [
                "format": fmt,
                "policy": policy,
                "exportedPath": exportPath ?? "",
                "content": res.output
            ]
            return ToolOutcome(
                markdown: res.output,
                structuredContent: structured,
                isError: res.exitCode != 0
            )

        case "manage_app":
            guard let action = arguments["action"] as? String else {
                return ToolOutcome(markdown: "Missing required `action` argument.", structuredContent: nil, isError: true)
            }
            switch action {
            case "list":
                let settings = ConfigStore.load()
                let apps = settings.monitoredApps.map(CLIRunner.appDictionary)
                let lines = settings.monitoredApps.map { app in
                    "- **\(app.name)** (`\(app.id)`): enabled=\(app.enabled), countries=`\(app.expectedCountries.isEmpty ? "-" : app.expectedCountries)`, policy=`\(app.customPolicyName.isEmpty ? "-" : app.customPolicyName)`, port=\(app.customProxyPort)"
                }
                return ToolOutcome(
                    markdown: "### Monitored Apps (\(apps.count))\n\n" + lines.joined(separator: "\n"),
                    structuredContent: ["apps": apps],
                    isError: false
                )
            case "route":
                guard let appQuery = arguments["app"] as? String, !appQuery.isEmpty else {
                    return ToolOutcome(markdown: "`manage_app(action: \"route\")` requires `app`.", structuredContent: nil, isError: true)
                }
                let domains = (arguments["domains"] as? String).map {
                    $0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                }
                let patterns = (arguments["pattern"] as? String).map {
                    $0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                }
                let outcome = CLIRunner.upsertMonitoredApp(CLIRunner.AppRouteRequest(
                    appQuery: appQuery,
                    bundlePath: arguments["bundle_path"] as? String,
                    processPatterns: patterns,
                    policy: arguments["policy"] as? String,
                    countries: arguments["countries"] as? String,
                    domains: domains,
                    proxyHost: arguments["host"] as? String,
                    proxyPort: arguments["port"] as? Int,
                    ipLock: arguments["ip_lock"] as? Bool,
                    killSwitch: arguments["kill_switch"] as? Bool
                ))
                if outcome.exitCode == 0 && (arguments["verify"] as? Bool) == true {
                    let verifyOutcome = CLIRunner.verifyAppRoute(
                        appQuery: appQuery,
                        explicitCountries: arguments["countries"] as? String
                    )
                    var merged = outcome.structured
                    merged["verification"] = verifyOutcome.structured
                    merged["verified"] = verifyOutcome.passed
                    return ToolOutcome(
                        markdown: "**App routed:** \(outcome.message)\n\n"
                            + (verifyOutcome.passed ? "**Live verify PASS:** " : "**Live verify FAILED (rules not active or node geo mismatch):** ")
                            + verifyOutcome.message,
                        structuredContent: merged,
                        isError: !verifyOutcome.passed
                    )
                }
                return ToolOutcome(
                    markdown: outcome.exitCode == 0
                        ? "**App routed:** \(outcome.message)\n\n_Backup created; call `undo_last_fix` to revert. Next, call `generate_proxy_rules` to get updated rules for the proxy client, then call `verify_route`._"
                        : "**Failed:** \(outcome.message)",
                    structuredContent: outcome.structured,
                    isError: outcome.exitCode != 0
                )
            case "remove":
                guard let appQuery = arguments["app"] as? String, !appQuery.isEmpty else {
                    return ToolOutcome(markdown: "`manage_app(action: \"remove\")` requires `app`.", structuredContent: nil, isError: true)
                }
                let outcome = CLIRunner.removeMonitoredApp(appQuery: appQuery)
                return ToolOutcome(
                    markdown: outcome.message,
                    structuredContent: outcome.structured,
                    isError: outcome.exitCode != 0
                )
            default:
                return ToolOutcome(markdown: "Unknown `manage_app` action: `\(action)`", structuredContent: nil, isError: true)
            }

        case "verify_route":
            let outcome = CLIRunner.verifyAppRoute(
                appQuery: arguments["app"] as? String,
                explicitURL: arguments["url"] as? String,
                explicitCountries: arguments["countries"] as? String,
                explicitHost: arguments["host"] as? String,
                explicitPort: arguments["port"] as? Int
            )
            return ToolOutcome(
                markdown: (outcome.passed ? "**Verify PASS:** " : "**Verify FAILED:** ") + outcome.message,
                structuredContent: outcome.structured,
                isError: !outcome.passed
            )

        case "list_proxy_nodes":
            var args = ["--json"]
            if (arguments["probe"] as? Bool) ?? true {
                args.append("--probe")
            }
            if let port = arguments["port"] as? Int, port > 0 {
                args += ["--port", "\(port)"]
            }
            let res = CLIRunner.runNodesCommand(args: args, style: .plain())
            let structured = decodeJSONObject(res.output)
            return ToolOutcome(
                markdown: "### Proxy Nodes & Active Exits\n\n```json\n\(res.output)\n```",
                structuredContent: structured,
                isError: res.exitCode != 0
            )

        case "run_kill_switch_dry_run":
            let res = CLIRunner.dryRunOutput(asJSON: true, style: .plain())
            let structured = decodeJSONObject(res.output)
            let steps = (structured?["steps"] as? [[String: Any]]) ?? []
            var md = ["### Kill Switch Sandbox Dry-Run", ""]
            for s in steps {
                let pass = (s["passed"] as? Bool) == true ? "PASS" : "FAIL"
                md.append("- **[\(pass)] \(s["title"] as? String ?? "")**: \(s["detail"] as? String ?? "")")
            }
            return ToolOutcome(
                markdown: md.joined(separator: "\n"),
                structuredContent: structured,
                isError: res.exitCode != 0
            )

        case "get_config":
            let settings = ConfigStore.load()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(settings),
               let text = String(data: data, encoding: .utf8) {
                let structured = decodeJSONObject(text)
                let md = """
                ### AI NetGuard Configuration

                - Auto-detect proxy: `\(settings.autoDetectProxy)` (`\(settings.proxyHost):\(settings.proxyPort)`)
                - Kill Switch: `\(settings.killSwitchEnabled)` (`\(settings.killSwitchAction.rawValue)`, IP drift: `\(settings.killSwitchOnExitIPDrift)`)
                - Expected exit baseline: `\(settings.expectedExitIP.isEmpty ? "unset" : settings.expectedExitIP)` (`\(settings.expectedExitCountry.isEmpty ? "-" : settings.expectedExitCountry)`)
                - Monitored apps enabled: `\(settings.monitoredApps.filter(\.enabled).count)` / `\(settings.monitoredApps.count)`
                """
                return ToolOutcome(markdown: md, structuredContent: structured, isError: false)
            }
            return ToolOutcome(markdown: "Failed to encode AppSettings", structuredContent: nil, isError: true)

        case "get_traffic_stats":
            let records = StatsStore.load()
            let sortedDays = records.values.sorted { $0.dateKey > $1.dateKey }.prefix(14)
            let aiSummary = AISessionLogScanner.scan()
            let obj: [String: Any] = [
                "days": sortedDays.map { d in
                    [
                        "date": d.dateKey,
                        "bytesIn": d.totalBytesIn,
                        "bytesOut": d.totalBytesOut,
                        "safetyPercent": d.safetyPercent,
                        "leakEvents": d.leakEvents,
                        "sessions": d.sessionIds.count,
                        "averageLatencyMs": d.averageLatencyMs as Any
                    ] as [String: Any]
                },
                "aiSessions7d": [
                    "todaySessions": aiSummary.todaySessions,
                    "weekSessions": aiSummary.weekSessions,
                    "todayTurns": aiSummary.todayTurns,
                    "weekTurns": aiSummary.weekTurns,
                    "todayTotalTokens": aiSummary.todayTotalTokens,
                    "todayInputTokens": aiSummary.todayInputTokens,
                    "todayOutputTokens": aiSummary.todayOutputTokens,
                    "todayCacheReadTokens": aiSummary.todayCacheReadTokens,
                    "weekTotalTokens": aiSummary.weekTotalTokens,
                    "lastActiveModel": aiSummary.lastActiveModel ?? "",
                    "scannedFiles": aiSummary.scannedFiles
                ]
            ]
            var md: [String] = [
                "### AI NetGuard Traffic & Session Stats",
                "",
                "- Today tokens: **\(ByteFormatter.tokens(aiSummary.todayTotalTokens))** (\(aiSummary.todayTurns) turns, \(aiSummary.todaySessions) sessions)",
                "- 7-day tokens: **\(ByteFormatter.tokens(aiSummary.weekTotalTokens))** (\(aiSummary.weekTurns) turns, \(aiSummary.weekSessions) sessions)",
                ""
            ]
            if !sortedDays.isEmpty {
                md.append("| Date | Traffic | Safety | Leaks | Avg Latency |")
                md.append("|---|---|---:|---:|---:|")
                for d in sortedDays.prefix(7) {
                    let lat = d.averageLatencyMs.map { "\($0)ms" } ?? "-"
                    md.append("| \(d.dateKey) | \(ByteFormatter.total(d.totalBytes)) | \(String(format: "%.1f%%", d.safetyPercent)) | \(d.leakEvents) | \(lat) |")
                }
            }
            return ToolOutcome(markdown: md.joined(separator: "\n"), structuredContent: obj, isError: false)

        default:
            return ToolOutcome(markdown: "Unknown tool: `\(name)`", structuredContent: nil, isError: true)
        }
    }

    // MARK: - Markdown Formatters for Agent Context

    private static func formatStatusMarkdown(payload: CLIAuditPayload) -> String {
        let exitStr: String
        if let p = payload.claudeProbe, let ip = p.ip, !ip.isEmpty {
            exitStr = "`\(ip)` (\(p.country ?? "?")/\(p.colo ?? "-"), \(p.latencyMs ?? 0)ms)"
        } else {
            exitStr = payload.health.proxyPortOpen ? "not probed" : "offline"
        }
        let tunStr = payload.health.activeTunnels.isEmpty
            ? "none"
            : payload.health.activeTunnels.map { "\($0.label):\($0.interface)" }.joined(separator: ", ")

        var lines: [String] = [
            "### AI NetGuard Network Status",
            "",
            "- **Proxy:** \(payload.health.detectedProxySource) `\(payload.health.detectedProxyHost):\(payload.health.detectedProxyPort)` (\(payload.health.proxyPortOpen ? "online" : "offline"))",
            "- **Tunnels:** \(tunStr)",
            "- **Exit Probe:** \(exitStr)",
            "- **Protection:** Kill Switch `\(payload.settings.killSwitchEnabled ? payload.settings.killSwitchAction.shortLabel : "off")` · Claude CLI `\(payload.health.claudeSettingsBound ? "bound" : "unbound")`",
            "",
            "| App | PIDs | Primary Route | Proxy / Policy | Conns | Leak |",
            "|---|---:|---|---|---:|---|"
        ]
        for snap in payload.snapshots {
            let route: String = {
                if snap.hasPartialTunnelWarning { return "部分 TUN" }
                if snap.hasTunnelOnlyWarning { return "仅 TUN" }
                return snap.primaryRoute?.shortLabel ?? (snap.isRunning ? "Idle" : "Stopped")
            }()
            let proxyDesc = snap.config.hasCustomProxy
                ? ":\(snap.config.customProxyPort)" + (snap.config.customPolicyName.isEmpty ? "" : " (\(snap.config.customPolicyName))")
                : (snap.config.customPolicyName.isEmpty ? "Global" : "Global (\(snap.config.customPolicyName))")
            let leakFlag: String = {
                if snap.hasDirectLeak || snap.exitIPDriftMessage != nil { return "LEAK/DRIFT" }
                if snap.hasPartialTunnelWarning {
                    return "PARTIAL_TUN (explicit: \(snap.explicitProxyProcesses.joined(separator: ",")); tun: \(snap.tunProcesses.joined(separator: ",")))"
                }
                if snap.hasTunnelOnlyWarning {
                    return "TUN_ONLY (\(snap.tunProcesses.joined(separator: ",")))"
                }
                return "OK"
            }()
            lines.append("| \(snap.config.name) | \(snap.pids.count) | \(route) | \(proxyDesc) | \(snap.connections.count) | \(leakFlag) |")
        }
        return lines.joined(separator: "\n")
    }

    private static func formatAuditMarkdown(payload: CLIAuditPayload) -> String {
        let report = payload.report
        let grade = TerminalUI.gradeFor(score: report.score)
        var lines: [String] = [
            "### AI NetGuard Security Audit — **\(report.score)/100 (Grade \(grade.letter): \(grade.label))**",
            "",
            "| Check | Score | Status | Detail |",
            "|---|---:|---|---|"
        ]
        for item in report.items {
            let badge = item.passed ? (item.points == item.maxPoints ? "PASS" : "WARN") : "FAIL"
            lines.append("| \(item.title) | \(item.points)/\(item.maxPoints) | \(badge) | \(item.detail) |")
        }
        let pending = report.items.filter { !$0.passed || $0.points < $0.maxPoints }
        if !pending.isEmpty {
            lines.append("")
            lines.append("**Recommended remediations:**")
            for item in pending {
                if let g = item.guidance {
                    lines.append("- **\(item.title):** \(g)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func decodeJSONObject(_ jsonString: String) -> [String: Any]? {
        guard let data = jsonString.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    // MARK: - Framing & Serialization

    private static func extractNextMessage(from buffer: inout Data) -> Data? {
        while let first = buffer.first, first == 0x0A || first == 0x0D || first == 0x20 || first == 0x09 {
            buffer.removeFirst()
        }
        guard !buffer.isEmpty else { return nil }

        let headerPrefix = Data("Content-Length:".utf8)
        if buffer.count >= headerPrefix.count,
           String(decoding: buffer.prefix(headerPrefix.count), as: UTF8.self).caseInsensitiveCompare("Content-Length:") == .orderedSame {
            guard let separatorRange = buffer.range(of: Data("\r\n\r\n".utf8)) ?? buffer.range(of: Data("\n\n".utf8)) else {
                return nil
            }
            let headerStr = String(decoding: buffer[..<separatorRange.lowerBound], as: UTF8.self)
            var contentLength = 0
            for line in headerStr.components(separatedBy: .newlines) {
                let parts = line.split(separator: ":", maxSplits: 1)
                if parts.count == 2 && parts[0].trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("Content-Length") == .orderedSame {
                    contentLength = Int(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                }
            }
            let bodyStart = separatorRange.upperBound
            guard contentLength > 0, buffer.count >= bodyStart + contentLength else {
                return nil
            }
            let body = Data(buffer[bodyStart..<(bodyStart + contentLength)])
            buffer.removeSubrange(0..<(bodyStart + contentLength))
            return body
        }

        guard let nlIndex = buffer.firstIndex(of: 0x0A) else {
            return nil
        }
        let lineData = Data(buffer[..<nlIndex])
        buffer.removeSubrange(0...nlIndex)
        return lineData
    }

    private static func jsonResult(id: Any, result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private static func jsonError(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private static func writeJSONLine(_ response: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: response, options: [.sortedKeys]) else {
            return
        }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
        fflush(stdout)
    }
}
