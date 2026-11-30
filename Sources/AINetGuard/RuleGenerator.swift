import Foundation

enum RuleGenerator {
    struct ServiceRuleSpec {
        let domains: [String]
        let exactDomains: [String]
        let cidrs: [String]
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
                cidrs: ["160.79.104.0/23"]
            )
        case .openai:
            return ServiceRuleSpec(
                domains: [
                    "openai.com", "chatgpt.com", "oaistatic.com", "oaiusercontent.com",
                    "auth0.com", "identrust.com", "arkoselabs.com"
                ],
                exactDomains: ["challenges.cloudflare.com"],
                cidrs: []
            )
        case .cursor:
            return ServiceRuleSpec(
                domains: ["cursor.sh", "cursor.com", "cursorapi.com", "anysphere.co"],
                exactDomains: [],
                cidrs: []
            )
        case .grok:
            return ServiceRuleSpec(
                domains: ["x.ai", "grok.com", "grok.x.ai"],
                exactDomains: ["challenges.cloudflare.com"],
                cidrs: []
            )
        case .gemini:
            return ServiceRuleSpec(
                domains: [
                    "gemini.google.com", "generativelanguage.googleapis.com",
                    "aistudio.google.com", "makersuite.google.com", "antigravity.google"
                ],
                exactDomains: ["alkalimakersuite-pa.clients6.google.com"],
                cidrs: []
            )
        }
    }

    static func generate(
        format: RuleClientFormat,
        services: Set<RuleServiceGroup>,
        policyName: String
    ) -> String {
        let policy = policyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "PROXY"
            : policyName.trimmingCharacters(in: .whitespacesAndNewlines)

        let activeServices = RuleServiceGroup.allCases.filter { services.contains($0) }
        var domainSuffixes: [String] = []
        var exactDomains: [String] = []
        var cidrs: [String] = []
        var quicDomains: [String] = []

        for svc in activeServices {
            let s = spec(for: svc)
            for d in s.domains where !domainSuffixes.contains(d) {
                domainSuffixes.append(d)
            }
            for e in s.exactDomains where !exactDomains.contains(e) {
                exactDomains.append(e)
            }
            for c in s.cidrs where !cidrs.contains(c) {
                cidrs.append(c)
            }
            if svc == .claude {
                quicDomains.append(contentsOf: ["claude.ai", "anthropic.com"])
            } else if svc == .openai {
                quicDomains.append(contentsOf: ["chatgpt.com", "openai.com"])
            } else if svc == .grok {
                quicDomains.append("grok.com")
            }
        }

        switch format {
        case .shadowrocket:
            var lines: [String] = [
                "#!name=AI NetGuard 防风控锁死 (\(policy))",
                "#!desc=由 AI NetGuard 生成：锁死指定 AI 域名与关联风控接口走 \(policy)，拦截 QUIC 防侧漏",
                "",
                "[Rule]"
            ]
            if !quicDomains.isEmpty {
                lines.append("# 1. 拦截 QUIC (UDP 443)，强制走 TCP 代理")
                for q in quicDomains {
                    lines.append("AND,((PROTOCOL,UDP),(DEST-PORT,443),(DOMAIN-SUFFIX,\(q))),REJECT")
                }
                lines.append("")
            }
            lines.append("# 2. AI 核心业务与风控关联域名")
            for e in exactDomains {
                lines.append("DOMAIN,\(e),\(policy)")
            }
            for d in domainSuffixes {
                lines.append("DOMAIN-SUFFIX,\(d),\(policy)")
            }
            if !cidrs.isEmpty {
                lines.append("")
                lines.append("# 3. 官方 IP 段兜底（不触发本地 DNS 解析）")
                for c in cidrs {
                    lines.append("IP-CIDR,\(c),\(policy),no-resolve")
                }
            }
            return lines.joined(separator: "\n")

        case .clash:
            var lines: [String] = [
                "# 由 AI NetGuard 生成（粘贴到 Clash / Mihomo 配置的 rules: 顶部）",
                "rules:"
            ]
            for q in quicDomains {
                lines.append("  - AND,((NETWORK,UDP),(DST-PORT,443),(DOMAIN-SUFFIX,\(q))),REJECT")
            }
            for e in exactDomains {
                lines.append("  - DOMAIN,\(e),\(policy)")
            }
            for d in domainSuffixes {
                lines.append("  - DOMAIN-SUFFIX,\(d),\(policy)")
            }
            for c in cidrs {
                lines.append("  - IP-CIDR,\(c),\(policy),no-resolve")
            }
            return lines.joined(separator: "\n")

        case .surge:
            var lines: [String] = [
                "#!name=AI NetGuard 防风控模块",
                "#!desc=锁死 AI 出站走 \(policy)，拦截 QUIC 防侧漏",
                "",
                "[Rule]"
            ]
            for q in quicDomains {
                lines.append("AND,((PROTOCOL,UDP),(DEST-PORT,443),(DOMAIN-SUFFIX,\(q))),REJECT")
            }
            for e in exactDomains {
                lines.append("DOMAIN,\(e),\(policy)")
            }
            for d in domainSuffixes {
                lines.append("DOMAIN-SUFFIX,\(d),\(policy)")
            }
            for c in cidrs {
                lines.append("IP-CIDR,\(c),\(policy),no-resolve")
            }
            return lines.joined(separator: "\n")

        case .quantumultX:
            var lines: [String] = [
                "# 由 AI NetGuard 生成（粘贴到 Quantumult X [filter_local] 顶部）"
            ]
            for e in exactDomains {
                lines.append("host, \(e), \(policy)")
            }
            for d in domainSuffixes {
                lines.append("host-suffix, \(d), \(policy)")
            }
            for c in cidrs {
                lines.append("ip-cidr, \(c), \(policy)")
            }
            return lines.joined(separator: "\n")
        }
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
                    "打开 Shadowrocket → 底部「配置」→「模块」",
                    "点击「+」新建本地模块（或导入导出的 .module 文件）",
                    "粘贴规则并开启该模块，确认节点名与客户端节点或策略组同名"
                ],
                tip: "已包含 QUIC (UDP 443) 阻断规则，防止回退直连侧漏。",
                appPaths: ["/Applications/Shadowrocket.app", "\(NSHomeDirectory())/Applications/Shadowrocket.app"]
            )
        case .clash:
            return RuleClientGuide(
                steps: [
                    "打开 Clash Verge / Mihomo Party / ClashX →「配置 / Profiles」",
                    "编辑当前订阅的「覆写规则 (Append Rules / Merge)」",
                    "将 rules 粘贴到规则列表顶部（MATCH 之前）并重载配置"
                ],
                tip: "若订阅自动更新，建议放到「全局/单订阅覆写」中以免覆盖。",
                appPaths: [
                    "/Applications/Clash Verge.app",
                    "/Applications/Mihomo Party.app",
                    "/Applications/ClashX Pro.app",
                    "/Applications/ClashX.app",
                    "/Applications/FlClash.app"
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

    static func detectedAnyProxyApp() -> (name: String, path: String)? {
        let candidates = [
            "/Applications/Shadowrocket.app",
            "/Applications/Clash Verge.app",
            "/Applications/Mihomo Party.app",
            "/Applications/ClashX Pro.app",
            "/Applications/ClashX.app",
            "/Applications/FlClash.app",
            "/Applications/Surge.app",
            "/Applications/Quantumult X.app",
            "/Applications/Stash.app"
        ]
        let fm = FileManager.default
        for path in candidates where fm.fileExists(atPath: path) {
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            return (name, path)
        }
        return nil
    }
}
