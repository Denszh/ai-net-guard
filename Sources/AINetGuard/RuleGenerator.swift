import Foundation

enum RuleGenerator {
    struct ServiceRuleSpec {
        let domains: [String]
        let exactDomains: [String]
        let cidrs: [String]
        let quicDomains: [String]
    }

    struct CustomAppRuleSpec: Hashable {
        let appName: String
        let policy: String
        let domains: [String]
        let processNames: [String]
    }

    struct ResolvedServiceRules {
        let service: RuleServiceGroup
        let policy: String
        let exactDomains: [String]
        let domainSuffixes: [String]
        let cidrs: [String]
    }

    struct ResolvedCustomAppRules {
        let appName: String
        let policy: String
        let domainSuffixes: [String]
        let processNames: [String]
    }

    static func customApps(from settings: AppSettings, fallbackPolicy: String? = nil) -> [CustomAppRuleSpec] {
        let fallback = (fallbackPolicy ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var specs: [CustomAppRuleSpec] = []
        for app in settings.monitoredApps where app.enabled {
            let pol = app.customPolicyName.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedPol = pol.isEmpty ? fallback : pol
            let explicitDomains = app.customRuleDomains
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }

            if app.builtInRuleServiceGroup != nil {
                guard !explicitDomains.isEmpty, !resolvedPol.isEmpty else { continue }
                specs.append(CustomAppRuleSpec(
                    appName: app.name,
                    policy: resolvedPol,
                    domains: explicitDomains,
                    processNames: []
                ))
                continue
            }

            guard !pol.isEmpty || !explicitDomains.isEmpty else { continue }
            let effectivePolicy = resolvedPol.isEmpty ? "PROXY" : resolvedPol
            let domains = explicitDomains.isEmpty
                ? MonitoredAppConfig.suggestedRuleDomains(forAppName: app.name, id: app.id)
                : explicitDomains
            specs.append(CustomAppRuleSpec(
                appName: app.name,
                policy: effectivePolicy,
                domains: domains,
                processNames: app.inferredProcessNames
            ))
        }
        return specs
    }

    private static func spec(for service: RuleServiceGroup) -> ServiceRuleSpec {
        switch service {
        case .claude:
            return ServiceRuleSpec(
                domains: [
                    "claude.ai", "claude.com", "claude.codes", "anthropic.com", "claudeusercontent.com",
                    "statsig.com", "statsigapi.net", "featuregates.org",
                    "intercom.io", "intercomcdn.com", "stripe.com", "stripe.network"
                ],
                exactDomains: ["challenges.cloudflare.com"],
                cidrs: ["160.79.104.0/23"],
                quicDomains: ["claude.ai", "anthropic.com"]
            )
        case .openai:
            return ServiceRuleSpec(
                domains: [
                    "openai.com", "chatgpt.com", "oaistatic.com", "oaiusercontent.com",
                    "auth0.com", "identrust.com", "arkoselabs.com"
                ],
                exactDomains: ["challenges.cloudflare.com"],
                cidrs: [],
                quicDomains: ["chatgpt.com", "openai.com"]
            )
        case .cursor:
            return ServiceRuleSpec(
                domains: ["cursor.sh", "cursor.com", "cursorapi.com", "anysphere.co"],
                exactDomains: ["www.cloudflare.com"],
                cidrs: [],
                quicDomains: []
            )
        case .grok:
            return ServiceRuleSpec(
                domains: ["x.ai", "grok.com", "grok.x.ai"],
                exactDomains: ["challenges.cloudflare.com"],
                cidrs: [],
                quicDomains: ["grok.com"]
            )
        case .gemini:
            return ServiceRuleSpec(
                domains: [
                    "gemini.google.com", "generativelanguage.googleapis.com",
                    "aistudio.google.com", "makersuite.google.com", "antigravity.google",
                    "cloudcode-pa.googleapis.com", "daily-cloudcode-pa.googleapis.com",
                    "antigravity-pa.googleapis.com"
                ],
                exactDomains: ["alkalimakersuite-pa.clients6.google.com", "speed.cloudflare.com"],
                cidrs: [],
                quicDomains: []
            )
        }
    }

    static func generate(
        format: RuleClientFormat,
        services: Set<RuleServiceGroup>,
        policyName: String,
        perServicePolicies: [RuleServiceGroup: String] = [:],
        customApps: [CustomAppRuleSpec] = []
    ) -> String {
        let defaultPolicy = policyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "PROXY"
            : policyName.trimmingCharacters(in: .whitespacesAndNewlines)

        let activeServices = RuleServiceGroup.allCases.filter { services.contains($0) }
        var seenExact = Set<String>()
        var seenDomain = Set<String>()
        var seenCidr = Set<String>()
        var seenProc = Set<String>()
        var quicDomains: [String] = []
        var grouped: [ResolvedServiceRules] = []

        for svc in activeServices {
            let s = spec(for: svc)
            let rawOverride = perServicePolicies[svc]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let policy = rawOverride.isEmpty ? defaultPolicy : rawOverride

            let ex = s.exactDomains.filter { seenExact.insert($0).inserted }
            let dom = s.domains.filter { seenDomain.insert($0).inserted }
            let cid = s.cidrs.filter { seenCidr.insert($0).inserted }
            for q in s.quicDomains where !quicDomains.contains(q) {
                quicDomains.append(q)
            }
            if !ex.isEmpty || !dom.isEmpty || !cid.isEmpty {
                grouped.append(ResolvedServiceRules(
                    service: svc,
                    policy: policy,
                    exactDomains: ex,
                    domainSuffixes: dom,
                    cidrs: cid
                ))
            }
        }

        var resolvedCustomApps: [ResolvedCustomAppRules] = []
        for custom in customApps {
            let pol = custom.policy.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectivePolicy = pol.isEmpty ? defaultPolicy : pol
            let dom = custom.domains
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty && seenDomain.insert($0).inserted }
            let procs = custom.processNames
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seenProc.insert($0.lowercased()).inserted }
            if !dom.isEmpty || !procs.isEmpty {
                resolvedCustomApps.append(ResolvedCustomAppRules(
                    appName: custom.appName,
                    policy: effectivePolicy,
                    domainSuffixes: dom,
                    processNames: procs
                ))
            }
        }

        switch format {
        case .shadowrocket:
            return renderSectionedRules(
                header: [
                    "#!name=AI NetGuard 防风控锁死 (\(defaultPolicy))",
                    "#!desc=由 AI NetGuard 生成：锁死指定 AI 域名走对应节点，拦截 QUIC 防侧漏",
                    "",
                    "[Rule]"
                ],
                quicLines: quicDomains.map { "AND,((PROTOCOL,UDP),(DEST-PORT,443),(DOMAIN-SUFFIX,\($0))),REJECT" },
                grouped: grouped,
                customApps: resolvedCustomApps,
                supportsProcessRules: false
            )

        case .surge:
            return renderSectionedRules(
                header: [
                    "#!name=AI NetGuard 防风控模块",
                    "#!desc=锁死 AI 出站走对应策略，拦截 QUIC 防侧漏",
                    "",
                    "[Rule]"
                ],
                quicLines: quicDomains.map { "AND,((PROTOCOL,UDP),(DEST-PORT,443),(DOMAIN-SUFFIX,\($0))),REJECT" },
                grouped: grouped,
                customApps: resolvedCustomApps,
                supportsProcessRules: true
            )

        case .loon:
            return renderSectionedRules(
                header: [
                    "#!name=AI NetGuard 防风控插件",
                    "#!desc=锁死 AI 出站走对应节点/策略组",
                    "",
                    "[Rule]"
                ],
                quicLines: quicDomains.map { "AND,((PROTOCOL,UDP),(DEST-PORT,443),(DOMAIN-SUFFIX,\($0))),REJECT" },
                grouped: grouped,
                customApps: resolvedCustomApps,
                supportsProcessRules: true
            )

        case .surfboard:
            return renderSectionedRules(
                header: [
                    "# 由 AI NetGuard 生成（粘贴到 Surfboard 配置 [Rule] 区块顶部）",
                    "[Rule]"
                ],
                quicLines: quicDomains.map { "AND,((PROTOCOL,UDP),(DEST-PORT,443),(DOMAIN-SUFFIX,\($0))),REJECT" },
                grouped: grouped,
                customApps: resolvedCustomApps,
                supportsProcessRules: true
            )

        case .clash:
            var lines: [String] = [
                "# 由 AI NetGuard 生成（适用于 Clash Verge / FlClash / Stash / Mihomo 的 rules: 顶部）",
                "rules:"
            ]
            if !quicDomains.isEmpty {
                lines.append("  # 1. 拦截 QUIC (UDP 443)")
                for q in quicDomains {
                    lines.append("  - AND,((NETWORK,UDP),(DST-PORT,443),(DOMAIN-SUFFIX,\(q))),REJECT")
                }
            }
            for item in grouped {
                lines.append("  # \(item.service.rawValue) → \(item.policy)")
                for e in item.exactDomains {
                    lines.append("  - DOMAIN,\(e),\(item.policy)")
                }
                for d in item.domainSuffixes {
                    lines.append("  - DOMAIN-SUFFIX,\(d),\(item.policy)")
                }
                for c in item.cidrs {
                    lines.append("  - IP-CIDR,\(c),\(item.policy),no-resolve")
                }
            }
            for custom in resolvedCustomApps {
                lines.append("  # 自定义应用: \(custom.appName) → \(custom.policy)")
                for p in custom.processNames {
                    lines.append("  - PROCESS-NAME,\(p),\(custom.policy)")
                }
                for d in custom.domainSuffixes {
                    lines.append("  - DOMAIN-SUFFIX,\(d),\(custom.policy)")
                }
            }
            return lines.joined(separator: "\n")

        case .quantumultX:
            var lines: [String] = [
                "# 由 AI NetGuard 生成（粘贴到 Quantumult X [filter_local] 顶部）"
            ]
            for item in grouped {
                lines.append("# \(item.service.rawValue) → \(item.policy)")
                for e in item.exactDomains {
                    lines.append("host, \(e), \(item.policy)")
                }
                for d in item.domainSuffixes {
                    lines.append("host-suffix, \(d), \(item.policy)")
                }
                for c in item.cidrs {
                    lines.append("ip-cidr, \(c), \(item.policy)")
                }
            }
            for custom in resolvedCustomApps {
                lines.append("# 自定义应用: \(custom.appName) → \(custom.policy)")
                if custom.domainSuffixes.isEmpty {
                    lines.append("# Quantumult X 需按域名匹配，请为 \(custom.appName) 补充 customRuleDomains")
                } else {
                    for d in custom.domainSuffixes {
                        lines.append("host-suffix, \(d), \(custom.policy)")
                    }
                }
            }
            return lines.joined(separator: "\n")

        case .singBox:
            var routeRules: [[String: Any]] = []
            if !quicDomains.isEmpty {
                routeRules.append([
                    "protocol": "quic",
                    "domain_suffix": quicDomains,
                    "outbound": "block"
                ])
            }
            // Merge grouped entries that share the same outbound policy for compact JSON
            var orderedPolicies: [String] = []
            var exactByPolicy: [String: [String]] = [:]
            var suffixByPolicy: [String: [String]] = [:]
            var cidrByPolicy: [String: [String]] = [:]
            var procByPolicy: [String: [String]] = [:]

            for item in grouped {
                if !orderedPolicies.contains(item.policy) {
                    orderedPolicies.append(item.policy)
                }
                exactByPolicy[item.policy, default: []].append(contentsOf: item.exactDomains)
                suffixByPolicy[item.policy, default: []].append(contentsOf: item.domainSuffixes)
                cidrByPolicy[item.policy, default: []].append(contentsOf: item.cidrs)
            }
            for custom in resolvedCustomApps {
                if !orderedPolicies.contains(custom.policy) {
                    orderedPolicies.append(custom.policy)
                }
                suffixByPolicy[custom.policy, default: []].append(contentsOf: custom.domainSuffixes)
                procByPolicy[custom.policy, default: []].append(contentsOf: custom.processNames)
            }

            for pol in orderedPolicies {
                var ruleObj: [String: Any] = ["outbound": pol]
                if let procs = procByPolicy[pol], !procs.isEmpty { ruleObj["process_name"] = procs }
                if let ex = exactByPolicy[pol], !ex.isEmpty { ruleObj["domain"] = ex }
                if let suf = suffixByPolicy[pol], !suf.isEmpty { ruleObj["domain_suffix"] = suf }
                if let cid = cidrByPolicy[pol], !cid.isEmpty { ruleObj["ip_cidr"] = cid }
                routeRules.append(ruleObj)
            }

            let root: [String: Any] = [
                "route": [
                    "rules": routeRules
                ]
            ]
            if let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]),
               let jsonStr = String(data: data, encoding: .utf8) {
                return jsonStr
            }
            return "{}"
        }
    }

    private static func renderSectionedRules(
        header: [String],
        quicLines: [String],
        grouped: [ResolvedServiceRules],
        customApps: [ResolvedCustomAppRules] = [],
        supportsProcessRules: Bool = false
    ) -> String {
        var lines = header
        if !quicLines.isEmpty {
            lines.append("# 1. 拦截 QUIC (UDP 443)，强制走 TCP 代理")
            lines.append(contentsOf: quicLines)
            lines.append("")
        }
        lines.append("# 2. AI 域名与风控分流规则")
        for item in grouped {
            lines.append("# \(item.service.rawValue) → \(item.policy)")
            for e in item.exactDomains {
                lines.append("DOMAIN,\(e),\(item.policy)")
            }
            for d in item.domainSuffixes {
                lines.append("DOMAIN-SUFFIX,\(d),\(item.policy)")
            }
            for c in item.cidrs {
                lines.append("IP-CIDR,\(c),\(item.policy),no-resolve")
            }
        }
        for custom in customApps {
            lines.append("# 自定义应用: \(custom.appName) → \(custom.policy)")
            if supportsProcessRules {
                for p in custom.processNames {
                    lines.append("PROCESS-NAME,\(p),\(custom.policy)")
                }
            } else if custom.domainSuffixes.isEmpty {
                lines.append("# 此客户端需按域名分流，请为 \(custom.appName) 补充规则域名")
            }
            for d in custom.domainSuffixes {
                lines.append("DOMAIN-SUFFIX,\(d),\(custom.policy)")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func exportToDownloads(content: String, format: RuleClientFormat) -> Result<URL, Error> {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        let slug: String = {
            switch format {
            case .shadowrocket: return "shadowrocket"
            case .clash: return "clash"
            case .surge: return "surge"
            case .quantumultX: return "quanx"
            case .loon: return "loon"
            case .surfboard: return "surfboard"
            case .singBox: return "singbox"
            }
        }()
        let fileURL = downloads.appendingPathComponent("ai-netguard-\(slug).\(format.fileExtension)")
        do {
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
            return .success(fileURL)
        } catch {
            return .failure(error)
        }
    }

    struct RuleClientGuide {
        let steps: [String]
        let tip: String
        let appPaths: [String]
    }

    static func guide(for format: RuleClientFormat) -> RuleClientGuide {
        switch format {
        case .shadowrocket:
            return RuleClientGuide(
                steps: [
                    "先点上方「复制规则」，再打开 Shadowrocket → 底部「配置」→「模块」",
                    "点右上角「+」输入名称（如 ai-netguard.module）→ 点该模块「编辑纯文本」粘贴保存并开启",
                    "或直接编辑当前生效配置（.conf）→「编辑纯文本」，将 [Rule] 内容粘到规则最顶部；节点名需与客户端同名"
                ],
                tip: "Shadowrocket 无本地导入按钮，请直接复制纯文本粘贴；已包含 QUIC (UDP 443) 阻断规则防侧漏。",
                appPaths: ["/Applications/Shadowrocket.app", "\(NSHomeDirectory())/Applications/Shadowrocket.app"]
            )
        case .clash:
            return RuleClientGuide(
                steps: [
                    "打开 FlClash / Clash Verge / Stash / Mihomo Party →「配置 / Profiles」",
                    "编辑当前订阅的「覆写规则 (Append Rules / Merge / Script)」",
                    "将 rules 粘贴到规则列表顶部（MATCH 之前）并重载配置"
                ],
                tip: "FlClash / Clash Verge / Stash 均通用此 YAML rules 格式，建议通过订阅覆写防被更新覆盖。",
                appPaths: [
                    "/Applications/FlClash.app",
                    "/Applications/Clash Verge.app",
                    "/Applications/Stash.app",
                    "/Applications/Mihomo Party.app",
                    "/Applications/ClashX Pro.app",
                    "/Applications/ClashX.app"
                ]
            )
        case .surge:
            return RuleClientGuide(
                steps: [
                    "打开 Surge →「模块 (Module)」→ 新建本地模块（或双击导出的 .sgmodule）",
                    "粘贴上方内容并勾选启用该模块",
                    "确认规则里的策略名与当前节点或策略组名称一致"
                ],
                tip: "模块启用后可随时在「模块」列表一键开关。",
                appPaths: ["/Applications/Surge.app", "\(NSHomeDirectory())/Applications/Surge.app"]
            )
        case .quantumultX:
            return RuleClientGuide(
                steps: [
                    "打开 Quantumult X →「配置文件」→ 编辑当前配置",
                    "找到 [filter_local] 区块，将上方规则粘贴到区块顶部",
                    "保存配置，并确认策略名与现有节点策略组一致"
                ],
                tip: "建议放在现有分流规则最前面以确保优先命中。",
                appPaths: ["/Applications/Quantumult X.app", "\(NSHomeDirectory())/Applications/Quantumult X.app"]
            )
        case .loon:
            return RuleClientGuide(
                steps: [
                    "打开 Loon →「插件 (Plugin)」→ 新建本地插件或导入 .plugin",
                    "粘贴上方 [Rule] 规则并开启该插件",
                    "确保策略名与 Loon 中的节点/策略组名称一致"
                ],
                tip: "Loon 原生支持 [Rule] 插件格式，开启后优先级高于全局分流。",
                appPaths: ["/Applications/Loon.app", "\(NSHomeDirectory())/Applications/Loon.app"]
            )
        case .surfboard:
            return RuleClientGuide(
                steps: [
                    "打开 Surfboard → 编辑当前「配置 (.conf)」",
                    "将上方 [Rule] 规则粘贴到现有规则列表最顶部",
                    "保存并重新连接，确认节点/策略组名称完全一致"
                ],
                tip: "Surfboard 兼容 Surge 风格 [Rule] 语法，可与托管订阅配置配合使用。",
                appPaths: ["/Applications/Surfboard.app", "\(NSHomeDirectory())/Applications/Surfboard.app"]
            )
        case .singBox:
            return RuleClientGuide(
                steps: [
                    "打开 Hiddify / sing-box / NekoBox / v2rayN → 路由规则 / 自定义配置",
                    "将 route.rules 合并到当前配置文件的 route.rules 数组最顶部",
                    "把 outbound 字段改为你配置中对应的出站 tag（拦截 QUIC 对应 block）"
                ],
                tip: "适用于 sing-box 内核系客户端及 v2rayN / Hiddify。",
                appPaths: [
                    "/Applications/Hiddify.app",
                    "/Applications/sing-box.app",
                    "/Applications/NekoBox.app",
                    "/Applications/v2rayN.app",
                    "/Applications/V2RayU.app"
                ]
            )
        }
    }

    static func detectedClientApp(for format: RuleClientFormat) -> (name: String, path: String)? {
        let fm = FileManager.default
        for path in guide(for: format).appPaths where fm.fileExists(atPath: path) {
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            return (name, path)
        }
        return nil
    }

    static func detectedClientFormat(proxySource: String = "") -> RuleClientFormat {
        let candidateName = !proxySource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? proxySource
            : (detectedAnyProxyApp()?.name ?? "")
        let n = candidateName.lowercased()
        if n.contains("clash") || n.contains("flclash") || n.contains("stash") || n.contains("mihomo") { return .clash }
        if n.contains("surge") { return .surge }
        if n.contains("quantumult") || n.contains("quanx") { return .quantumultX }
        if n.contains("loon") { return .loon }
        if n.contains("surfboard") { return .surfboard }
        if n.contains("sing-box") || n.contains("singbox") || n.contains("hiddify") || n.contains("v2ray") { return .singBox }
        return .shadowrocket
    }

    static func cliFormatArg(_ format: RuleClientFormat) -> String {
        switch format {
        case .shadowrocket: return "shadowrocket"
        case .clash: return "clash"
        case .surge: return "surge"
        case .quantumultX: return "quantumultx"
        case .loon: return "loon"
        case .surfboard: return "surfboard"
        case .singBox: return "singbox"
        }
    }

    static func detectedAnyProxyApp() -> (name: String, path: String)? {
        let candidates = [
            "/Applications/Shadowrocket.app",
            "/Applications/FlClash.app",
            "/Applications/Clash Verge.app",
            "/Applications/Stash.app",
            "/Applications/Mihomo Party.app",
            "/Applications/ClashX Pro.app",
            "/Applications/ClashX.app",
            "/Applications/Surge.app",
            "/Applications/Quantumult X.app",
            "/Applications/Loon.app",
            "/Applications/Surfboard.app",
            "/Applications/Hiddify.app",
            "/Applications/sing-box.app",
            "/Applications/v2rayN.app"
        ]
        let fm = FileManager.default
        for path in candidates where fm.fileExists(atPath: path) {
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            return (name, path)
        }
        return nil
    }
}
