import Darwin
import Foundation

enum MCPServer {
    static let supportedProtocolVersion = "2024-11-05"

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
                        "tools": [:]
                    ],
                    "serverInfo": [
                        "name": "ai-netguard",
                        "version": CLIRunner.version
                    ]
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
            let (text, isError) = executeTool(name: name, arguments: args)
            return jsonResult(
                id: safeID,
                result: [
                    "content": [
                        ["type": "text", "text": text]
                    ],
                    "isError": isError
                ]
            )

        default:
            return jsonError(id: safeID, code: -32601, message: "Method not found: \(method)")
        }
    }

    static func toolDefinitions() -> [[String: Any]] {
        [
            [
                "name": "get_network_status",
                "description": "Inspect active macOS proxy, VPN TUN interfaces, running AI apps, socket routes, and exit IP probe.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "probe_exit": [
                            "type": "boolean",
                            "description": "Whether to probe current exit IP via detected local proxy (default: true)."
                        ]
                    ]
                ]
            ],
            [
                "name": "run_health_audit",
                "description": "Run AI NetGuard's 6-point security audit (0-100 score) and return structured findings, guidance, and recommended CLI fix commands.",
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
                "description": "Modify AI NetGuard configuration or ~/.claude/settings.json to remediate security audit issues. Changes hot-reload into the menu bar app within 3 seconds.",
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
                                "fix_all"
                            ],
                            "description": "Remediation action to perform."
                        ],
                        "host": ["type": "string", "description": "Proxy host (optional, defaults to detected proxy host)."],
                        "port": ["type": "integer", "description": "Proxy port (optional, defaults to detected proxy port)."],
                        "auto_detect": ["type": "boolean", "description": "For set_proxy: enable automatic system/port proxy detection."],
                        "kill_switch_action": [
                            "type": "string",
                            "enum": ["freeze", "terminate", "alert"],
                            "description": "Kill switch reaction mode when leak is detected."
                        ],
                        "ip_drift_protect": ["type": "boolean", "description": "For enable_kill_switch: also trigger Kill Switch when exit IP changes within same country."],
                        "app_id": ["type": "string", "description": "For set_geo_fence / set_ip_lock: app id or name (e.g. claude, cursor)."],
                        "enabled": ["type": "boolean", "description": "For set_ip_lock: enable or disable per-app strict exit IP lock."],
                        "countries": ["type": "string", "description": "Allowed or blocked ISO country codes, e.g. 'JP' or '!CN,!HK'."],
                        "ip_prefix": ["type": "string", "description": "Required exit IP prefix, e.g. '198.51.100.'."]
                    ],
                    "required": ["action"]
                ]
            ],
            [
                "name": "generate_proxy_rules",
                "description": "Generate AI outbound anti-leak & QUIC-reject rules for Shadowrocket, Clash/Mihomo, Surge, or Quantumult X, and optionally save to a file.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "format": [
                            "type": "string",
                            "enum": ["shadowrocket", "clash", "surge", "quantumultx"]
                        ],
                        "policy": ["type": "string", "description": "Proxy node or policy group name (default: PROXY)."],
                        "services": [
                            "type": "string",
                            "description": "Comma-separated services: claude,openai,cursor,grok,gemini."
                        ],
                        "export_path": ["type": "string", "description": "Optional file path to save generated rules."]
                    ],
                    "required": ["format"]
                ]
            ],
            [
                "name": "run_kill_switch_dry_run",
                "description": "Run non-destructive 3-step Kill Switch sandbox simulation (/bin/sleep + SIGSTOP/SIGCONT or SIGTERM).",
                "inputSchema": [
                    "type": "object",
                    "properties": [:]
                ]
            ],
            [
                "name": "get_config",
                "description": "Read current AI NetGuard AppSettings configuration JSON.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:]
                ]
            ],
            [
                "name": "get_traffic_stats",
                "description": "Get persistent 30-day traffic stats, safety rate, leak events, and local AI session token totals.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:]
                ]
            ]
        ]
    }

    private static func executeTool(name: String, arguments: [String: Any]) -> (String, Bool) {
        switch name {
        case "get_network_status":
            let probe = (arguments["probe_exit"] as? Bool) ?? true
            return (CLIRunner.statusOutput(asJSON: true, probeExit: probe), false)

        case "run_health_audit":
            let probe = (arguments["probe_exit"] as? Bool) ?? true
            let (out, _) = CLIRunner.auditOutput(asJSON: true, probeExit: probe)
            return (out, false)

        case "apply_fix":
            guard let action = arguments["action"] as? String else {
                return ("Missing required 'action' argument.", true)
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
                    return ("set_geo_fence requires app_id", true)
                }
                args = ["geo", "--app", appId]
                if let c = arguments["countries"] as? String { args += ["--countries", c] }
                if let p = arguments["ip_prefix"] as? String { args += ["--ip-prefix", p] }
            case "set_ip_lock":
                guard let appId = arguments["app_id"] as? String, !appId.isEmpty else {
                    return ("set_ip_lock requires app_id", true)
                }
                let on = (arguments["enabled"] as? Bool) ?? true
                args = ["ip-lock", "--app", appId, on ? "--on" : "--off"]
            case "fix_all":
                args = ["all"]
            default:
                return ("Unknown action: \(action)", true)
            }
            let res = CLIRunner.runFixCommand(args: args)
            return (res.output, res.exitCode != 0)

        case "generate_proxy_rules":
            guard let fmt = arguments["format"] as? String else {
                return ("Missing required 'format' argument.", true)
            }
            var args = ["--format", fmt]
            if let policy = arguments["policy"] as? String, !policy.isEmpty {
                args += ["--policy", policy]
            }
            if let services = arguments["services"] as? String, !services.isEmpty {
                args += ["--services", services]
            }
            if let out = arguments["export_path"] as? String, !out.isEmpty {
                args += ["--out", out]
            }
            let res = CLIRunner.runRulesCommand(args: args)
            return (res.output, res.exitCode != 0)

        case "run_kill_switch_dry_run":
            let res = CLIRunner.dryRunOutput(asJSON: true)
            return (res.output, res.exitCode != 0)

        case "get_config":
            let settings = ConfigStore.load()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(settings), let text = String(data: data, encoding: .utf8) {
                return (text, false)
            }
            return ("Failed to encode AppSettings", true)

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
            return (CLIRunner.prettyJSON(obj), false)

        default:
            return ("Unknown tool: \(name)", true)
        }
    }

    private static func extractNextMessage(from buffer: inout Data) -> Data? {
        // Trim leading newlines / spaces
        while let first = buffer.first, first == 0x0A || first == 0x0D || first == 0x20 || first == 0x09 {
            buffer.removeFirst()
        }
        guard !buffer.isEmpty else { return nil }

        // Support LSP/Content-Length framing if client uses headers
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

        // Standard MCP stdio uses newline-delimited JSON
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
