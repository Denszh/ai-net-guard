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

    static func perServicePolicies(from settings: AppSettings) -> [RuleServiceGroup: String] {
        var map: [RuleServiceGroup: String] = [:]
        for app in settings.monitoredApps where app.enabled {
            let pol = app.customPolicyName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pol.isEmpty, let target = app.builtInRuleServiceGroup else { continue }
            if (map[target] ?? "").isEmpty {
                map[target] = pol
            }
        }
        return map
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
        customApps: [CustomAppRuleSpec] = [],
        moduleName: String? = nil
    ) -> String {
        let defaultPolicy = policyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "PROXY"
            : policyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let customModuleName = moduleName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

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
            let resolvedName = customModuleName.isEmpty ? "AI NetGuard 防风控锁死 (\(defaultPolicy))" : customModuleName
            return renderSectionedRules(
                header: [
                    "#!name=\(resolvedName)",
                    "#!desc=由 AI NetGuard 生成：锁死指定域名走对应节点，拦截 QUIC 防侧漏（单应用独立模块，取消勾选即停用）",
                    "",
                    "[Rule]"
                ],
                quicLines: quicDomains.map { "AND,((PROTOCOL,UDP),(DEST-PORT,443),(DOMAIN-SUFFIX,\($0))),REJECT" },
                grouped: grouped,
                customApps: resolvedCustomApps,
                supportsProcessRules: false
            )

        case .surge:
            let resolvedName = customModuleName.isEmpty ? "AI NetGuard 防风控模块" : customModuleName
            return renderSectionedRules(
                header: [
                    "#!name=\(resolvedName)",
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
            let resolvedName = customModuleName.isEmpty ? "AI NetGuard 防风控插件" : customModuleName
            return renderSectionedRules(
                header: [
                    "#!name=\(resolvedName)",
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

    enum ClientDeliveryMode: String {
        case configFile = "config-file"
        case urlScheme = "url-scheme"
        case uiOnly = "ui-only"
    }

    static func deliveryMode(for format: RuleClientFormat) -> ClientDeliveryMode {
        switch format {
        case .clash, .surge, .singBox:
            return .configFile
        case .shadowrocket:
            return .urlScheme
        case .quantumultX, .loon, .surfboard:
            return .uiOnly
        }
    }

    /// Merges generated `[Rule]` lines into an existing Shadowrocket `.conf` (or
    /// builds a minimal `.conf` if `baseConf` is nil), automatically repairing
    /// the `FINAL,,PROXY` empty-value trap into `FINAL,PROXY`.
    static func buildShadowrocketConf(
        baseConf: String?,
        ruleBlock: String,
        defaultFinalPolicy: String = "PROXY"
    ) -> String {
        let extractedRules = ruleBlock
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter {
                !$0.isEmpty
                    && !$0.hasPrefix("#")
                    && $0 != "[Rule]"
            }

        let cleanFinal = defaultFinalPolicy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "PROXY"
            : defaultFinalPolicy.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let baseConf, !baseConf.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            var lines = [
                "[General]",
                "bypass-system = true",
                "skip-proxy = 127.0.0.1, 192.168.0.0/16, 10.0.0.0/8, 172.16.0.0/12, localhost, *.local",
                "",
                "[Rule]"
            ]
            lines.append(contentsOf: extractedRules)
            lines.append("FINAL,\(cleanFinal)")
            return lines.joined(separator: "\n") + "\n"
        }

        var outputLines: [String] = []
        var insertedAtRuleHeader = false
        var sawRuleSection = false
        var sawFinal = false
        let existingRuleSet = Set(extractedRules)

        for rawLine in baseConf.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.caseInsensitiveCompare("[Rule]") == .orderedSame {
                sawRuleSection = true
                outputLines.append(rawLine)
                if !insertedAtRuleHeader {
                    outputLines.append(contentsOf: extractedRules)
                    insertedAtRuleHeader = true
                }
                continue
            }
            // Repair Shadowrocket's `FINAL,,PROXY` empty-option trap
            if trimmed.uppercased().hasPrefix("FINAL,") {
                sawFinal = true
                let parts = trimmed.split(separator: ",", omittingEmptySubsequences: false).map {
                    String($0).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if parts.count >= 3 && parts[1].isEmpty {
                    let target = parts[2].isEmpty ? cleanFinal : parts[2]
                    outputLines.append("FINAL,\(target)")
                } else if parts.count == 2 && !parts[1].isEmpty {
                    outputLines.append("FINAL,\(parts[1])")
                } else {
                    outputLines.append("FINAL,\(cleanFinal)")
                }
                continue
            }
            if sawRuleSection && existingRuleSet.contains(trimmed) {
                continue
            }
            outputLines.append(rawLine)
        }

        if !sawRuleSection {
            outputLines.append("")
            outputLines.append("[Rule]")
            outputLines.append(contentsOf: extractedRules)
        }
        if !sawFinal {
            outputLines.append("FINAL,\(cleanFinal)")
        }
        return outputLines.joined(separator: "\n") + "\n"
    }

    /// Generates a standalone single-app rule block (for Shadowrocket/Surge/Loon per-app Modules).
    /// 给 Shadowrocket 配置的 [Rule] 段补 `no-resolve`：
    /// 仅处理 IP-CIDR / IP-CIDR6 / GEOIP / IP-ASN 开头且尚未带 no-resolve 的规则行（大小写不敏感），
    /// 其他段、空行、注释行原样保留，行数不变。返回补丁后的文本和修改行数。
    static func patchNoResolve(confText: String) -> (patched: String, changedCount: Int) {
        let keywords = ["IP-CIDR", "IP-CIDR6", "GEOIP", "IP-ASN"]
        let usesCRLF = confText.contains("\r\n")
        let normalized = confText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var inRuleSection = false
        var count = 0
        var out: [String] = []
        for line in normalized.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                inRuleSection = trimmed.caseInsensitiveCompare("[Rule]") == .orderedSame
                out.append(line)
                continue
            }
            let isCandidate = inRuleSection
                && !trimmed.isEmpty
                && !trimmed.hasPrefix("#") && !trimmed.hasPrefix(";")
                && keywords.contains { trimmed.range(of: $0, options: [.caseInsensitive, .anchored]) != nil }
                && trimmed.range(of: "no-resolve", options: .caseInsensitive) == nil
            if isCandidate {
                out.append(line + ",no-resolve")
                count += 1
            } else {
                out.append(line)
            }
        }
        let joined = out.joined(separator: "\n")
        return (usesCRLF ? joined.replacingOccurrences(of: "\n", with: "\r\n") : joined, count)
    }

    static func generateSingleApp(
        format: RuleClientFormat,
        app: MonitoredAppConfig,
        defaultPolicy: String = "PROXY",
        moduleNameOverride: String? = nil
    ) -> (moduleName: String, rules: String) {
        let trimmedOverride = moduleNameOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedModuleName = (trimmedOverride?.isEmpty == false ? trimmedOverride : nil)
            ?? "AI NetGuard · \(app.name)"
        let pol = app.customPolicyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectivePol = pol.isEmpty ? defaultPolicy : pol

        let rules: String
        if let builtIn = app.builtInRuleServiceGroup {
            rules = generate(
                format: format,
                services: [builtIn],
                policyName: effectivePol,
                perServicePolicies: [builtIn: effectivePol],
                moduleName: resolvedModuleName
            )
        } else {
            let domains = app.customRuleDomains.isEmpty
                ? MonitoredAppConfig.suggestedRuleDomains(forAppName: app.name, id: app.id)
                : app.customRuleDomains
            let spec = CustomAppRuleSpec(
                appName: app.name,
                policy: effectivePol,
                domains: domains,
                processNames: app.inferredProcessNames
            )
            rules = generate(
                format: format,
                services: [],
                policyName: effectivePol,
                customApps: [spec],
                moduleName: resolvedModuleName
            )
        }
        return (resolvedModuleName, rules)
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
                    "唯一推荐（单应用独立纯文本模块）：点「复制单应用模块 / 复制规则」→ Shadowrocket「配置」→「模块」→ 右上角「+」→ 粘贴纯文本并勾选启用（以后取消分流只需取消勾选 ✓ 即可 1 秒生效）",
                    "严禁直接修改或覆盖当前启用的主配置文件（.conf，不论文件名是什么）：单应用分流不要写死进主 .conf，也不要用 shadowrocket add 往主配置里塞单应用规则（该命令仅用于从零生成一份全新完整配置）",
                    "切勿修改 iCloud 同步目录内的 .db 文件，不要用 FINAL,,PROXY（必须为 FINAL,PROXY）；若启用/停用模块后仍走旧节点，请检查当前启用的主 .conf 或其他已勾选重复模块中是否残留旧规则"
                ],
                tip: "Shadowrocket 模块优先级低于主 .conf 中已命中的规则，且修改完请用 ai-netguard verify 实测出口地区是否真正切换。",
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
            "/Applications/v2rayN.app",
            "/Applications/Crown.app"
        ]
        let fm = FileManager.default
        for path in candidates where fm.fileExists(atPath: path) {
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            return (name, path)
        }
        return nil
    }

    static func preferredProxyApp(for health: TunnelHealth) -> (name: String, path: String)? {
        let fm = FileManager.default
        if let activePath = health.detectedProxyAppPath,
           !activePath.isEmpty,
           fm.fileExists(atPath: activePath) {
            let name = (health.detectedProxyAppName?.isEmpty == false)
                ? health.detectedProxyAppName!
                : URL(fileURLWithPath: activePath).deletingPathExtension().lastPathComponent
            return (name, activePath)
        }
        if let activeName = health.detectedProxyAppName, !activeName.isEmpty {
            if let resolved = SystemCollectors.resolveProxyAppPath(forName: activeName) {
                return (activeName, resolved)
            }
            // 当前已识别到活跃的命令行代理（例如 crown-cli），不要误建议打开其他未使用的 GUI 客户端。
            if health.proxyPortOpen {
                return nil
            }
        }
        return detectedAnyProxyApp()
    }
}
