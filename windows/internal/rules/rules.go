package rules

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

type ServiceRuleSpec struct {
	Domains      []string
	ExactDomains []string
	CIDRs        []string
	QuicDomains  []string
}

type ResolvedServiceRules struct {
	Service        models.RuleServiceGroup
	Policy         string
	ExactDomains   []string
	DomainSuffixes []string
	CIDRs          []string
}

type RuleClientGuide struct {
	Steps    []string `json:"steps"`
	Tip      string   `json:"tip"`
	AppNames []string `json:"appNames"`
}

func specFor(svc models.RuleServiceGroup) ServiceRuleSpec {
	switch svc {
	case models.ServiceClaude:
		return ServiceRuleSpec{
			Domains: []string{
				"claude.ai", "claude.com", "claude.codes", "anthropic.com", "claudeusercontent.com",
				"statsig.com", "statsigapi.net", "featuregates.org",
				"intercom.io", "intercomcdn.com", "stripe.com", "stripe.network",
			},
			ExactDomains: []string{"challenges.cloudflare.com"},
			CIDRs:        []string{"160.79.104.0/23"},
			QuicDomains:  []string{"claude.ai", "anthropic.com"},
		}
	case models.ServiceOpenAI:
		return ServiceRuleSpec{
			Domains: []string{
				"openai.com", "chatgpt.com", "oaistatic.com", "oaiusercontent.com",
				"auth0.com", "identrust.com", "arkoselabs.com",
			},
			ExactDomains: []string{"challenges.cloudflare.com"},
			QuicDomains:  []string{"chatgpt.com", "openai.com"},
		}
	case models.ServiceCursor:
		return ServiceRuleSpec{
			Domains:      []string{"cursor.sh", "cursor.com", "cursorapi.com", "anysphere.co"},
			ExactDomains: []string{"www.cloudflare.com"},
		}
	case models.ServiceGrok:
		return ServiceRuleSpec{
			Domains:      []string{"x.ai", "grok.com", "grok.x.ai"},
			ExactDomains: []string{"challenges.cloudflare.com"},
			QuicDomains:  []string{"grok.com"},
		}
	case models.ServiceGemini:
		return ServiceRuleSpec{
			Domains: []string{
				"gemini.google.com", "generativelanguage.googleapis.com",
				"aistudio.google.com", "makersuite.google.com", "antigravity.google",
				"cloudcode-pa.googleapis.com", "daily-cloudcode-pa.googleapis.com",
				"antigravity-pa.googleapis.com",
			},
			ExactDomains: []string{"alkalimakersuite-pa.clients6.google.com", "speed.cloudflare.com"},
		}
	default:
		return ServiceRuleSpec{}
	}
}

func Generate(
	format models.RuleClientFormat,
	services map[models.RuleServiceGroup]bool,
	policyName string,
	perServicePolicies map[models.RuleServiceGroup]string,
) string {
	defaultPolicy := strings.TrimSpace(policyName)
	if defaultPolicy == "" {
		defaultPolicy = "PROXY"
	}

	seenExact := map[string]bool{}
	seenDomain := map[string]bool{}
	seenCIDR := map[string]bool{}
	seenQUIC := map[string]bool{}
	var quicDomains []string
	var grouped []ResolvedServiceRules

	for _, svc := range models.AllServiceGroups() {
		if !services[svc] {
			continue
		}
		s := specFor(svc)
		pol := strings.TrimSpace(perServicePolicies[svc])
		if pol == "" {
			pol = defaultPolicy
		}

		var ex, dom, cid []string
		for _, e := range s.ExactDomains {
			if !seenExact[e] {
				seenExact[e] = true
				ex = append(ex, e)
			}
		}
		for _, d := range s.Domains {
			if !seenDomain[d] {
				seenDomain[d] = true
				dom = append(dom, d)
			}
		}
		for _, c := range s.CIDRs {
			if !seenCIDR[c] {
				seenCIDR[c] = true
				cid = append(cid, c)
			}
		}
		for _, q := range s.QuicDomains {
			if !seenQUIC[q] {
				seenQUIC[q] = true
				quicDomains = append(quicDomains, q)
			}
		}
		if len(ex) > 0 || len(dom) > 0 || len(cid) > 0 {
			grouped = append(grouped, ResolvedServiceRules{
				Service:        svc,
				Policy:         pol,
				ExactDomains:   ex,
				DomainSuffixes: dom,
				CIDRs:          cid,
			})
		}
	}

	switch format {
	case models.RuleShadowrocket:
		return renderSectioned(
			[]string{
				fmt.Sprintf("#!name=AI NetGuard 防风控锁死 (%s)", defaultPolicy),
				"#!desc=由 AI NetGuard 生成：锁死指定 AI 域名走对应节点，拦截 QUIC 防侧漏",
				"",
				"[Rule]",
			},
			quicDomains,
			grouped,
		)
	case models.RuleSurge:
		return renderSectioned(
			[]string{
				"#!name=AI NetGuard 防风控模块",
				"#!desc=锁死 AI 出站走对应策略，拦截 QUIC 防侧漏",
				"",
				"[Rule]",
			},
			quicDomains,
			grouped,
		)
	case models.RuleLoon:
		return renderSectioned(
			[]string{
				"#!name=AI NetGuard 防风控插件",
				"#!desc=锁死 AI 出站走对应节点/策略组",
				"",
				"[Rule]",
			},
			quicDomains,
			grouped,
		)
	case models.RuleSurfboard:
		return renderSectioned(
			[]string{
				"# 由 AI NetGuard 生成（粘贴到 Surfboard 配置 [Rule] 区块顶部）",
				"[Rule]",
			},
			quicDomains,
			grouped,
		)
	case models.RuleClash:
		lines := []string{
			"# 由 AI NetGuard 生成（适用于 Clash Verge / FlClash / Mihomo Party / Stash 的 rules: 顶部）",
			"rules:",
		}
		if len(quicDomains) > 0 {
			lines = append(lines, "  # 1. 拦截 QUIC (UDP 443)")
			for _, q := range quicDomains {
				lines = append(lines, fmt.Sprintf("  - AND,((NETWORK,UDP),(DST-PORT,443),(DOMAIN-SUFFIX,%s)),REJECT", q))
			}
		}
		for _, item := range grouped {
			lines = append(lines, fmt.Sprintf("  # %s → %s", item.Service, item.Policy))
			for _, e := range item.ExactDomains {
				lines = append(lines, fmt.Sprintf("  - DOMAIN,%s,%s", e, item.Policy))
			}
			for _, d := range item.DomainSuffixes {
				lines = append(lines, fmt.Sprintf("  - DOMAIN-SUFFIX,%s,%s", d, item.Policy))
			}
			for _, c := range item.CIDRs {
				lines = append(lines, fmt.Sprintf("  - IP-CIDR,%s,%s,no-resolve", c, item.Policy))
			}
		}
		return strings.Join(lines, "\n")

	case models.RuleQuantumultX:
		lines := []string{
			"# 由 AI NetGuard 生成（粘贴到 Quantumult X [filter_local] 顶部）",
		}
		for _, item := range grouped {
			lines = append(lines, fmt.Sprintf("# %s → %s", item.Service, item.Policy))
			for _, e := range item.ExactDomains {
				lines = append(lines, fmt.Sprintf("host, %s, %s", e, item.Policy))
			}
			for _, d := range item.DomainSuffixes {
				lines = append(lines, fmt.Sprintf("host-suffix, %s, %s", d, item.Policy))
			}
			for _, c := range item.CIDRs {
				lines = append(lines, fmt.Sprintf("ip-cidr, %s, %s", c, item.Policy))
			}
		}
		return strings.Join(lines, "\n")

	case models.RuleSingBox:
		var routeRules []map[string]any
		if len(quicDomains) > 0 {
			routeRules = append(routeRules, map[string]any{
				"protocol":      "quic",
				"domain_suffix": quicDomains,
				"outbound":      "block",
			})
		}
		var orderedPolicies []string
		exactByPol := map[string][]string{}
		suffixByPol := map[string][]string{}
		cidrByPol := map[string][]string{}
		for _, item := range grouped {
			if _, exists := exactByPol[item.Policy]; !exists && len(suffixByPol[item.Policy]) == 0 && len(cidrByPol[item.Policy]) == 0 {
				orderedPolicies = append(orderedPolicies, item.Policy)
			}
			exactByPol[item.Policy] = append(exactByPol[item.Policy], item.ExactDomains...)
			suffixByPol[item.Policy] = append(suffixByPol[item.Policy], item.DomainSuffixes...)
			cidrByPol[item.Policy] = append(cidrByPol[item.Policy], item.CIDRs...)
		}
		for _, pol := range orderedPolicies {
			ruleObj := map[string]any{"outbound": pol}
			if ex := exactByPol[pol]; len(ex) > 0 {
				ruleObj["domain"] = ex
			}
			if suf := suffixByPol[pol]; len(suf) > 0 {
				ruleObj["domain_suffix"] = suf
			}
			if cid := cidrByPol[pol]; len(cid) > 0 {
				ruleObj["ip_cidr"] = cid
			}
			routeRules = append(routeRules, ruleObj)
		}
		root := map[string]any{
			"route": map[string]any{
				"rules": routeRules,
			},
		}
		b, err := json.MarshalIndent(root, "", "  ")
		if err != nil {
			return "{}"
		}
		return string(b)

	default:
		return ""
	}
}

func renderSectioned(header []string, quicDomains []string, grouped []ResolvedServiceRules) string {
	lines := append([]string{}, header...)
	if len(quicDomains) > 0 {
		lines = append(lines, "# 1. 拦截 QUIC (UDP 443)，强制走 TCP 代理")
		for _, q := range quicDomains {
			lines = append(lines, fmt.Sprintf("AND,((PROTOCOL,UDP),(DEST-PORT,443),(DOMAIN-SUFFIX,%s)),REJECT", q))
		}
		lines = append(lines, "")
	}
	lines = append(lines, "# 2. AI 域名与风控分流规则")
	for _, item := range grouped {
		lines = append(lines, fmt.Sprintf("# %s → %s", item.Service, item.Policy))
		for _, e := range item.ExactDomains {
			lines = append(lines, fmt.Sprintf("DOMAIN,%s,%s", e, item.Policy))
		}
		for _, d := range item.DomainSuffixes {
			lines = append(lines, fmt.Sprintf("DOMAIN-SUFFIX,%s,%s", d, item.Policy))
		}
		for _, c := range item.CIDRs {
			lines = append(lines, fmt.Sprintf("IP-CIDR,%s,%s,no-resolve", c, item.Policy))
		}
	}
	return strings.Join(lines, "\n")
}

func FormatSlug(format models.RuleClientFormat) string {
	switch format {
	case models.RuleShadowrocket:
		return "shadowrocket"
	case models.RuleClash:
		return "clash"
	case models.RuleSurge:
		return "surge"
	case models.RuleQuantumultX:
		return "quanx"
	case models.RuleLoon:
		return "loon"
	case models.RuleSurfboard:
		return "surfboard"
	case models.RuleSingBox:
		return "singbox"
	default:
		return "rules"
	}
}

func ExportToDownloads(content string, format models.RuleClientFormat) (string, error) {
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		home = os.TempDir()
	}
	downloads := filepath.Join(home, "Downloads")
	if err := os.MkdirAll(downloads, 0o755); err != nil {
		return "", err
	}
	filePath := filepath.Join(downloads, fmt.Sprintf("ai-netguard-%s.%s", FormatSlug(format), format.FileExtension()))
	if err := os.WriteFile(filePath, []byte(content), 0o644); err != nil {
		return "", err
	}
	return filePath, nil
}

func GuideFor(format models.RuleClientFormat) RuleClientGuide {
	switch format {
	case models.RuleClash:
		return RuleClientGuide{
			Steps: []string{
				"打开 Clash Verge / FlClash / Mihomo Party →「配置 / Profiles」",
				"右键当前订阅选择「编辑规则 / 全局扩展脚本 (Append Rules / Merge)」",
				"将 rules 粘贴到规则列表最顶部（MATCH 之前）并重载配置，同时确认开启 TUN 模式",
			},
			Tip:      "Windows 推荐 Clash Verge Rev / FlClash / Mihomo Party，使用扩展覆写规则可防止订阅更新时被覆盖。",
			AppNames: []string{"Clash Verge", "FlClash", "Mihomo Party", "Clash Nyanpasu"},
		}
	case models.RuleSingBox:
		return RuleClientGuide{
			Steps: []string{
				"打开 v2rayN / Hiddify / NekoBox / sing-box → 路由设置 / 自定义路由规则",
				"将 route.rules 合并到当前配置的 route.rules 数组最顶部",
				"把 outbound 字段改为你配置中对应的出站 tag（拦截 QUIC 对应 block）",
			},
			Tip:      "适用于 Windows 下的 v2rayN（sing-box 内核模式）、Hiddify 与 NekoBox。",
			AppNames: []string{"v2rayN", "Hiddify", "NekoBox", "sing-box"},
		}
	case models.RuleShadowrocket:
		return RuleClientGuide{
			Steps: []string{
				"复制上方规则文本，在 Shadowrocket →「配置」→「模块」新建纯文本模块粘贴保存",
				"或直接粘贴到主配置 .conf 的 [Rule] 区块最顶部",
			},
			Tip:      "已包含 QUIC (UDP 443) 阻断规则，防止浏览器/客户端走 UDP 侧漏。",
			AppNames: []string{"Shadowrocket"},
		}
	case models.RuleSurge:
		return RuleClientGuide{
			Steps: []string{
				"打开 Surge →「模块 (Module)」→ 新建本地模块或导入 .sgmodule",
				"粘贴上方内容并勾选启用，确认策略名一致",
			},
			Tip:      "模块启用后可随时在模块列表一键开关。",
			AppNames: []string{"Surge"},
		}
	case models.RuleQuantumultX:
		return RuleClientGuide{
			Steps: []string{
				"打开 Quantumult X → 编辑配置文件 [filter_local] 区块",
				"将规则粘贴至顶部保存，确保策略名与节点组一致",
			},
			Tip:      "放在现有分流规则最前面以确保优先命中。",
			AppNames: []string{"Quantumult X"},
		}
	case models.RuleLoon:
		return RuleClientGuide{
			Steps: []string{
				"打开 Loon →「插件 (Plugin)」→ 新建本地插件并粘贴开启",
			},
			Tip:      "Loon 插件规则优先级高于全局分流。",
			AppNames: []string{"Loon"},
		}
	case models.RuleSurfboard:
		return RuleClientGuide{
			Steps: []string{
				"打开 Surfboard → 编辑当前配置 .conf，将 [Rule] 粘贴到规则列表最顶部",
			},
			Tip:      "Surfboard 兼容 Surge 风格 [Rule] 语法。",
			AppNames: []string{"Surfboard"},
		}
	default:
		return RuleClientGuide{}
	}
}

func ParseFormat(raw string) (models.RuleClientFormat, bool) {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "clash", "mihomo", "flclash", "stash", "verge":
		return models.RuleClash, true
	case "singbox", "sing-box", "v2ray", "v2rayn", "hiddify", "nekobox":
		return models.RuleSingBox, true
	case "shadowrocket", "sr":
		return models.RuleShadowrocket, true
	case "surge":
		return models.RuleSurge, true
	case "quantumultx", "quanx", "qx":
		return models.RuleQuantumultX, true
	case "loon":
		return models.RuleLoon, true
	case "surfboard":
		return models.RuleSurfboard, true
	default:
		return "", false
	}
}

func ParseServiceGroup(raw string) (models.RuleServiceGroup, bool) {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "claude", "anthropic":
		return models.ServiceClaude, true
	case "openai", "chatgpt":
		return models.ServiceOpenAI, true
	case "cursor":
		return models.ServiceCursor, true
	case "grok", "xai":
		return models.ServiceGrok, true
	case "gemini", "antigravity":
		return models.ServiceGemini, true
	default:
		return "", false
	}
}

// PatchNoResolve 给 Shadowrocket 配置的 [Rule] 段补 no-resolve：仅处理 IP-CIDR / IP-CIDR6 / GEOIP / IP-ASN
// 开头且尚未带 no-resolve 的规则行（大小写不敏感）；其他段、空行、注释行原样保留，行数不变。
func PatchNoResolve(confText string) (string, int) {
	keywords := []string{"IP-CIDR", "IP-CIDR6", "GEOIP", "IP-ASN"}
	usesCRLF := strings.Contains(confText, "\r\n")
	normalized := strings.ReplaceAll(strings.ReplaceAll(confText, "\r\n", "\n"), "\r", "\n")
	lines := strings.Split(normalized, "\n")
	inRule := false
	changed := 0
	for i, line := range lines {
		trimmed := strings.TrimSpace(line)
		if strings.HasPrefix(trimmed, "[") && strings.HasSuffix(trimmed, "]") {
			inRule = strings.EqualFold(trimmed, "[Rule]")
			continue
		}
		if !inRule || trimmed == "" || strings.HasPrefix(trimmed, "#") || strings.HasPrefix(trimmed, ";") {
			continue
		}
		candidate := false
		for _, k := range keywords {
			if len(trimmed) >= len(k) && strings.EqualFold(trimmed[:len(k)], k) {
				candidate = true
				break
			}
		}
		if !candidate || strings.Contains(strings.ToLower(trimmed), "no-resolve") {
			continue
		}
		lines[i] = line + ",no-resolve"
		changed++
	}
	out := strings.Join(lines, "\n")
	if usesCRLF {
		out = strings.ReplaceAll(out, "\n", "\r\n")
	}
	return out, changed
}
