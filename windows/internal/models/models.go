package models

import (
	"fmt"
	"sort"
	"strings"
	"time"
)

const AppVersion = "1.3.18-win"

type RouteKind string

const (
	RouteProxyLock    RouteKind = "proxyLock"
	RouteShadowrocket RouteKind = "shadowrocketTUN"
	RouteATrust       RouteKind = "aTrust"
	RouteTailscale    RouteKind = "tailscale"
	RouteLocalIPC     RouteKind = "localIPC"
	RouteDirectLeak   RouteKind = "directLeak"
	RouteUnknown      RouteKind = "unknown"
)

func (r RouteKind) DisplayName() string {
	switch r {
	case RouteProxyLock:
		return "代理锁死"
	case RouteShadowrocket:
		return "VPN 隧道"
	case RouteATrust:
		return "内网 / 企业VPN"
	case RouteTailscale:
		return "Mesh / TS"
	case RouteLocalIPC:
		return "本地通信"
	case RouteDirectLeak:
		return "直连泄漏!"
	default:
		return "未知"
	}
}

func (r RouteKind) ShortLabel() string {
	switch r {
	case RouteProxyLock:
		return "代理锁死"
	case RouteShadowrocket:
		return "VPN TUN"
	case RouteATrust:
		return "内网"
	case RouteTailscale:
		return "Mesh"
	case RouteLocalIPC:
		return "本地 IPC"
	case RouteDirectLeak:
		return "直连泄漏!"
	default:
		return "未知"
	}
}

func (r RouteKind) PriorityRank() int {
	switch r {
	case RouteDirectLeak:
		return 100
	case RouteProxyLock:
		return 80
	case RouteShadowrocket:
		return 60
	case RouteATrust:
		return 40
	case RouteTailscale:
		return 30
	case RouteUnknown:
		return 20
	case RouteLocalIPC:
		return 10
	default:
		return 0
	}
}

type KillSwitchAction string

const (
	KillSwitchFreeze    KillSwitchAction = "freezeSIGSTOP"
	KillSwitchTerminate KillSwitchAction = "terminateSIGTERM"
	KillSwitchAlertOnly KillSwitchAction = "alertOnly"
)

func (a KillSwitchAction) DisplayName() string {
	switch a {
	case KillSwitchFreeze:
		return "冻结进程（不丢会话，代理恢复自动解冻）"
	case KillSwitchTerminate:
		return "自动退出进程（彻底掐断直连）"
	case KillSwitchAlertOnly:
		return "仅告警提示（不干预进程）"
	default:
		return string(a)
	}
}

func (a KillSwitchAction) ShortLabel() string {
	switch a {
	case KillSwitchFreeze:
		return "冻结防漏"
	case KillSwitchTerminate:
		return "自动退出"
	case KillSwitchAlertOnly:
		return "仅告警"
	default:
		return string(a)
	}
}

type MonitoredAppConfig struct {
	ID                    string   `json:"id"`
	Name                  string   `json:"name"`
	BundlePath            string   `json:"bundlePath,omitempty"`
	ProcessPatterns       []string `json:"processPatterns"`
	Enabled               bool     `json:"enabled"`
	IsPriority            bool     `json:"isPriority"`
	RequireExplicitProxy  bool     `json:"requireExplicitProxy"`
	ProtectWithKillSwitch bool     `json:"protectWithKillSwitch"`
	FreezeOnExitIPChange  bool     `json:"freezeOnExitIPChange"`
	IconSymbol            string   `json:"iconSymbol"`
	ExpectedCountries     string   `json:"expectedCountries"`
	ExpectedIPPrefix      string   `json:"expectedIPPrefix"`
	ProbeURL              string   `json:"probeURL"`
	CustomProxyHost       string   `json:"customProxyHost"`
	CustomProxyPort       int      `json:"customProxyPort"`
	CustomPolicyName      string   `json:"customPolicyName"`
}

func DefaultProbeURL(id string) string {
	switch id {
	case "claude":
		return "https://claude.ai/cdn-cgi/trace"
	case "chatgpt", "codex-cli":
		return "https://chatgpt.com/cdn-cgi/trace"
	case "cursor":
		return "https://www.cloudflare.com/cdn-cgi/trace"
	case "grokbot":
		return "https://grok.com/cdn-cgi/trace"
	case "antigravity", "gemini-cli":
		return "https://speed.cloudflare.com/cdn-cgi/trace"
	default:
		return "https://1.1.1.1/cdn-cgi/trace"
	}
}

func (m MonitoredAppConfig) HasGeoFenceRule() bool {
	return strings.TrimSpace(m.ExpectedCountries) != "" || strings.TrimSpace(m.ExpectedIPPrefix) != ""
}

func (m MonitoredAppConfig) HasCustomProxy() bool {
	return m.CustomProxyPort > 0
}

func (m MonitoredAppConfig) ResolvedProxy(globalHost string, globalPort int) (string, int) {
	if m.CustomProxyPort > 0 {
		h := strings.TrimSpace(m.CustomProxyHost)
		if h == "" {
			h = "127.0.0.1"
		}
		return h, m.CustomProxyPort
	}
	return globalHost, globalPort
}

type AppSettings struct {
	AutoDetectProxy          bool                 `json:"autoDetectProxy"`
	ProxyHost                string               `json:"proxyHost"`
	ProxyPort                int                  `json:"proxyPort"`
	ExpectedExitIP           string               `json:"expectedExitIP"`
	ExpectedExitCountry      string               `json:"expectedExitCountry"`
	RefreshIntervalSeconds   float64              `json:"refreshIntervalSeconds"`
	EnableLeakNotifications  bool                 `json:"enableLeakNotifications"`
	ShowSpeedInMenuBar       bool                 `json:"showSpeedInMenuBar"`
	MenuBarDisplayMode       string               `json:"menuBarDisplayMode"`
	KillSwitchEnabled        bool                 `json:"killSwitchEnabled"`
	KillSwitchAction         KillSwitchAction     `json:"killSwitchAction"`
	AutoResumeOnProxyRestore bool                 `json:"autoResumeOnProxyRestore"`
	KillSwitchOnExitIPDrift  bool                 `json:"killSwitchOnExitIPDrift"`
	ExitProbeIntervalSeconds float64              `json:"exitProbeIntervalSeconds"`
	ThemeMode                string               `json:"themeMode"`
	SettingsLayout           string               `json:"settingsLayout"`
	GlassTint                float64              `json:"glassTint"`
	AutoCheckUpdates           bool                 `json:"autoCheckUpdates"`
	ReceiveBetaUpdates         bool                 `json:"receiveBetaUpdates"`
	GuardProxyEnabled          bool                 `json:"guardProxyEnabled"`
	GuardProxyPort             int                  `json:"guardProxyPort"`
	GuardProxyCacheTTLSeconds  float64              `json:"guardProxyCacheTTLSeconds"`
	GuardProxyStrictNoCache    bool                 `json:"guardProxyStrictNoCache"`
	GuardProxyFailClosedOnQuit bool                 `json:"guardProxyFailClosedOnQuit"`
	MonitoredApps              []MonitoredAppConfig `json:"monitoredApps"`
}

func (s AppSettings) HasClaudeEnabled() bool {
	for _, a := range s.MonitoredApps {
		if a.Enabled && strings.EqualFold(a.ID, "claude") {
			return true
		}
	}
	return false
}

type GuardProxyStatus struct {
	Running               bool       `json:"running"`
	ListenAddr            string     `json:"listenAddr,omitempty"`
	ListenPort            int        `json:"listenPort"`
	UpstreamAddr          string     `json:"upstreamAddr,omitempty"`
	UpstreamOpen          bool       `json:"upstreamOpen"`
	CacheTTLSeconds       float64    `json:"cacheTTLSeconds"`
	StrictNoCache         bool       `json:"strictNoCache"`
	ProtectedDomainsCount int        `json:"protectedDomainsCount"`
	ActiveTunnelsCount    int        `json:"activeTunnelsCount"`
	AllowedCount          uint64     `json:"allowedCount"`
	BlockedCount          uint64     `json:"blockedCount"`
	KilledTunnelsCount    uint64     `json:"killedTunnelsCount"`
	LastVerifiedIP        string     `json:"lastVerifiedIP,omitempty"`
	LastVerifiedCountry   string     `json:"lastVerifiedCountry,omitempty"`
	LastVerifiedAt        *time.Time `json:"lastVerifiedAt,omitempty"`
	LastBlockReason       string     `json:"lastBlockReason,omitempty"`
	LastBlockHost         string     `json:"lastBlockHost,omitempty"`
	LastBlockAt           *time.Time `json:"lastBlockAt,omitempty"`
	LastError             string     `json:"lastError,omitempty"`
	ProxyLoopDetected     bool       `json:"proxyLoopDetected"`
}

type InstalledAppInfo struct {
	Name       string `json:"name"`
	BundlePath string `json:"bundlePath"`
}

type TunnelInfo struct {
	Interface string   `json:"interface"`
	Label     string   `json:"label"`
	IPs       []string `json:"ips"`
}

// InterfaceRole 描述网卡在路由表里扮演的角色：判断连接走哪条路，看本机地址属于哪张网卡，
// 而不是猜对端 IP 落在哪个网段。
type InterfaceRole string

const (
	// RoleFullTunnel 接管了默认出口的隧道（Clash / Mihomo / sing-box TUN、全局 VPN）
	RoleFullTunnel InterfaceRole = "fullTunnel"
	// RoleSplitTunnel 只接管部分网段的隧道（企业 VPN），即真正的“内网”
	RoleSplitTunnel InterfaceRole = "splitTunnel"
	// RoleMesh Tailscale 等 Mesh 组网
	RoleMesh InterfaceRole = "mesh"
	// RolePhysical 物理网卡：去公网就是直连
	RolePhysical InterfaceRole = "physical"
)

// IPv4Subnet 物理网卡所在的真实子网。
type IPv4Subnet struct {
	Network   uint32 `json:"network"`
	PrefixLen int    `json:"prefixLength"`
}

// Contains 判断 IPv4（主机序）是否落在该子网内。
func (s IPv4Subnet) Contains(ip uint32) bool {
	if s.PrefixLen <= 0 {
		return true
	}
	if s.PrefixLen >= 32 {
		return ip == s.Network
	}
	mask := ^uint32((1 << (32 - s.PrefixLen)) - 1)
	return ip&mask == s.Network&mask
}

type TunnelHealth struct {
	LocalIPRoles         map[string]InterfaceRole `json:"localIPRoles,omitempty"`
	LocalSubnets         []IPv4Subnet             `json:"localSubnets,omitempty"`
	DetectedProxyHost    string                   `json:"detectedProxyHost"`
	DetectedProxyPort    int                      `json:"detectedProxyPort"`
	DetectedProxySource  string                   `json:"detectedProxySource"`
	ProxyPortOpen        bool                     `json:"proxyPortOpen"`
	DetectedProxyAppName string                   `json:"detectedProxyAppName,omitempty"`
	DetectedProxyAppPath string                   `json:"detectedProxyAppPath,omitempty"`
	ShadowrocketTunnelUp bool                     `json:"shadowrocketTunnelUp"`
	ShadowrocketIface    string                   `json:"shadowrocketInterface,omitempty"`
	ShadowrocketIPs      map[string]bool          `json:"shadowrocketIPs,omitempty"`
	ATrustTunnelUp       bool                     `json:"aTrustTunnelUp"`
	ATrustIface          string                   `json:"aTrustInterface,omitempty"`
	ATrustIPs            map[string]bool          `json:"aTrustIPs,omitempty"`
	TailscaleTunnelUp    bool                     `json:"tailscaleTunnelUp"`
	TailscaleIface       string                   `json:"tailscaleInterface,omitempty"`
	TailscaleIPs         map[string]bool          `json:"tailscaleIPs,omitempty"`
	ActiveTunnels           []TunnelInfo             `json:"activeTunnels"`
	ClaudeSettingsBound     bool                     `json:"claudeSettingsBound"`
	ClaudeBoundToGuardProxy bool                     `json:"claudeBoundToGuardProxy,omitempty"`
	ClaudeBaseURL           string                   `json:"claudeBaseURL,omitempty"`
}

type ConnectionRecord struct {
	ID           string    `json:"id"`
	PID          int32     `json:"pid"`
	ProcessName  string    `json:"processName"`
	Proto        string    `json:"proto"`
	LocalIP      string    `json:"localIP"`
	LocalPort    int       `json:"localPort"`
	RemoteIP     string    `json:"remoteIP"`
	RemotePort   int       `json:"remotePort"`
	State        string    `json:"state"`
	RouteKind    RouteKind `json:"routeKind"`
	IsWebRTCLeak bool      `json:"isWebRTCLeak"`
}

func (c ConnectionRecord) LocalEndpoint() string {
	return fmt.Sprintf("%s:%d", c.LocalIP, c.LocalPort)
}

func (c ConnectionRecord) RemoteEndpoint() string {
	return fmt.Sprintf("%s:%d", c.RemoteIP, c.RemotePort)
}

type TrafficPoint struct {
	Timestamp       time.Time `json:"timestamp"`
	BytesInPerSec   float64   `json:"bytesInPerSec"`
	BytesOutPerSec  float64   `json:"bytesOutPerSec"`
	SafeBytesPerSec float64   `json:"safeBytesPerSec"`
	LeakBytesPerSec float64   `json:"leakBytesPerSec"`
}

type ExitProbeResult struct {
	TargetName      string    `json:"targetName"`
	IP              string    `json:"ip,omitempty"`
	Country         string    `json:"country,omitempty"`
	Colo            string    `json:"colo,omitempty"`
	LatencyMs       *int      `json:"latencyMs,omitempty"`
	Error           string    `json:"error,omitempty"`
	CheckedAt       time.Time `json:"checkedAt"`
	MatchesExpected *bool     `json:"matchesExpected,omitempty"`
}

type ExitIPQuality struct {
	IP                     string `json:"ip"`
	Country                string `json:"country"`
	City                   string `json:"city"`
	Org                    string `json:"org"`
	ISP                    string `json:"isp"`
	ASN                    string `json:"asn"`
	IsHostingDatacenter    bool   `json:"isHostingDatacenter"`
	IsUnsupportedForClaude bool   `json:"isUnsupportedForClaude"`
	Verdict                string `json:"verdict"`
	RiskHint               string `json:"riskHint,omitempty"`
	Timezone               string `json:"timezone,omitempty"`
	TimezoneOffsetSeconds  *int   `json:"timezoneOffsetSeconds,omitempty"`
}

type WebRTCLeakState string

const (
	WebRTCSafeProtected WebRTCLeakState = "safeProtected"
	WebRTCSafeBlocked   WebRTCLeakState = "safeBlocked"
	WebRTCLeaked        WebRTCLeakState = "leaked"
	WebRTCUnknown       WebRTCLeakState = "unknown"
)

type WebRTCProbeResult struct {
	Status         WebRTCLeakState `json:"status"`
	StunExposedIP  string          `json:"stunExposedIP,omitempty"`
	StunServer     string          `json:"stunServer,omitempty"`
	ActiveLeakApps []string        `json:"activeLeakApps"`
	Detail         string          `json:"detail"`
	CheckedAt      time.Time       `json:"checkedAt"`
}

type DNSLeakProbeStatus string

const (
	DNSLeakSafe         DNSLeakProbeStatus = "safe"
	DNSLeakSplitRouting DNSLeakProbeStatus = "splitRouting"
	DNSLeakLeaked       DNSLeakProbeStatus = "leaked"
	DNSLeakUnknown      DNSLeakProbeStatus = "unknown"
)

type DNSLeakProbeResult struct {
	Status            DNSLeakProbeStatus `json:"status"`
	ResolverIP        string             `json:"resolverIP,omitempty"`
	ResolverGeo       string             `json:"resolverGeo,omitempty"`
	EdnsIP            string             `json:"ednsIP,omitempty"`
	EdnsGeo           string             `json:"ednsGeo,omitempty"`
	ProxyResolverIP   string             `json:"proxyResolverIP,omitempty"`
	ProxyResolverGeo  string             `json:"proxyResolverGeo,omitempty"`
	DirectResolverIP  string             `json:"directResolverIP,omitempty"`
	DirectResolverGeo string             `json:"directResolverGeo,omitempty"`
	ProbeScope        string             `json:"probeScope,omitempty"`
	Detail            string             `json:"detail"`
	CheckedAt         time.Time          `json:"checkedAt"`
}

type AppRouteBreakdown struct {
	ExplicitCount  int
	TunCount       int
	DirectLeaks    []ConnectionRecord
	ExplicitProcs  []string
	TunProcs       []string
	LeakProcs      []string
	HasWebRTCLeak  bool
	HasDirectLeak  bool
	HasTunOnly     bool
	HasPartialTun  bool
}

func SummarizeAppRoutes(cfg MonitoredAppConfig, proxyPortOpen bool, nonIPC []ConnectionRecord) AppRouteBreakdown {
	var out AppRouteBreakdown
	seenExp := map[string]bool{}
	seenTun := map[string]bool{}
	seenLeak := map[string]bool{}
	for _, c := range nonIPC {
		proc := strings.TrimSpace(c.ProcessName)
		lowProc := strings.ToLower(proc)
		switch c.RouteKind {
		case RouteDirectLeak:
			out.DirectLeaks = append(out.DirectLeaks, c)
			if proc != "" && !seenLeak[lowProc] {
				seenLeak[lowProc] = true
				out.LeakProcs = append(out.LeakProcs, proc)
			}
		case RouteProxyLock:
			out.ExplicitCount++
			if proc != "" && !seenExp[lowProc] {
				seenExp[lowProc] = true
				out.ExplicitProcs = append(out.ExplicitProcs, proc)
			}
		case RouteShadowrocket:
			out.TunCount++
			if proc != "" && !seenTun[lowProc] {
				seenTun[lowProc] = true
				out.TunProcs = append(out.TunProcs, proc)
			}
		}
		if c.IsWebRTCLeak {
			out.HasWebRTCLeak = true
		}
	}
	sort.Strings(out.ExplicitProcs)
	sort.Strings(out.TunProcs)
	sort.Strings(out.LeakProcs)
	out.HasDirectLeak = len(out.DirectLeaks) > 0
	if cfg.RequireExplicitProxy && proxyPortOpen && !out.HasDirectLeak && out.TunCount > 0 {
		out.HasTunOnly = out.ExplicitCount == 0
		out.HasPartialTun = out.ExplicitCount > 0
	}
	return out
}

type AppNetworkSnapshot struct {
	Config               MonitoredAppConfig `json:"config"`
	IsRunning            bool               `json:"isRunning"`
	PIDs                 []int32            `json:"pids"`
	Connections          []ConnectionRecord `json:"connections"`
	LocalIPCConnections  []ConnectionRecord `json:"localIPCConnections"`
	TotalBytesIn         uint64             `json:"totalBytesIn"`
	TotalBytesOut        uint64             `json:"totalBytesOut"`
	SpeedInBps           float64            `json:"speedInBps"`
	SpeedOutBps          float64            `json:"speedOutBps"`
	History              []TrafficPoint     `json:"history"`
	PrimaryRoute            RouteKind          `json:"primaryRoute,omitempty"`
	HasDirectLeak           bool               `json:"hasDirectLeak"`
	HasWebRTCLeak           bool               `json:"hasWebRTCLeak"`
	HasTunnelOnlyWarning    bool               `json:"hasTunnelOnlyWarning"`
	HasPartialTunnelWarning bool               `json:"hasPartialTunnelWarning"`
	ExplicitProxyCount      int                `json:"explicitProxyCount"`
	TunConnectionsCount     int                `json:"tunConnectionsCount"`
	ExplicitProxyProcesses  []string           `json:"explicitProxyProcesses,omitempty"`
	TunProcesses            []string           `json:"tunProcesses,omitempty"`
	DirectLeakProcesses     []string           `json:"directLeakProcesses,omitempty"`
	IsFrozen                bool               `json:"isFrozen"`
	AppExitProbe         *ExitProbeResult   `json:"appExitProbe,omitempty"`
	GeoViolationMessage  string             `json:"geoViolationMessage,omitempty"`
	ExitIPDriftMessage   string             `json:"exitIPDriftMessage,omitempty"`
}

type NetworkSessionRecord struct {
	ID             string    `json:"id"`
	AppID          string    `json:"appId"`
	AppName        string    `json:"appName"`
	ProcessName    string    `json:"processName"`
	Proto          string    `json:"proto"`
	RemoteEndpoint string    `json:"remoteEndpoint"`
	RouteKind      RouteKind `json:"routeKind"`
	FirstSeen      time.Time `json:"firstSeen"`
	LastSeen       time.Time `json:"lastSeen"`
	HitCount       int       `json:"hitCount"`
	IsActive       bool      `json:"isActive"`
}

type FrozenAppInfo struct {
	ID       string    `json:"id"`
	AppName  string    `json:"appName"`
	PIDs     []int32   `json:"pids"`
	FrozenAt time.Time `json:"frozenAt"`
	Reason   string    `json:"reason"`
}

type LeakAlert struct {
	ID             string    `json:"id"`
	Timestamp      time.Time `json:"timestamp"`
	AppName        string    `json:"appName"`
	ProcessName    string    `json:"processName"`
	PID            int32     `json:"pid"`
	LocalEndpoint  string    `json:"localEndpoint"`
	RemoteEndpoint string    `json:"remoteEndpoint"`
	Severity       string    `json:"severity"`
	Message        string    `json:"message"`
}

type DailyStatsRecord struct {
	DateKey          string            `json:"dateKey"`
	TotalBytesIn     uint64            `json:"totalBytesIn"`
	TotalBytesOut    uint64            `json:"totalBytesOut"`
	BytesByApp       map[string]uint64 `json:"bytesByApp"`
	AppNames         map[string]string `json:"appNames"`
	SafeSamples      int               `json:"safeSamples"`
	LeakSamples      int               `json:"leakSamples"`
	LeakEvents       int               `json:"leakEvents"`
	SessionIDs       []string          `json:"sessionIds"`
	LatencySumMs     int               `json:"latencySumMs"`
	LatencyCount     int               `json:"latencyCount"`
	MonitoredSeconds float64           `json:"monitoredSeconds"`
}

func (d DailyStatsRecord) TotalBytes() uint64 {
	return d.TotalBytesIn + d.TotalBytesOut
}

func (d DailyStatsRecord) AverageLatencyMs() *int {
	if d.LatencyCount <= 0 {
		return nil
	}
	v := d.LatencySumMs / d.LatencyCount
	return &v
}

func (d DailyStatsRecord) SafetyPercent() float64 {
	total := d.SafeSamples + d.LeakSamples
	if total <= 0 {
		return 100.0
	}
	return float64(d.SafeSamples) / float64(total) * 100.0
}

type AISessionSummary struct {
	TodayTurns           int    `json:"todayTurns"`
	WeekTurns            int    `json:"weekTurns"`
	TodaySessions        int    `json:"todaySessions"`
	WeekSessions         int    `json:"weekSessions"`
	TodayInputTokens     int    `json:"todayInputTokens"`
	TodayOutputTokens    int    `json:"todayOutputTokens"`
	TodayCacheReadTokens int    `json:"todayCacheReadTokens"`
	WeekTotalTokens      int    `json:"weekTotalTokens"`
	LastActiveModel      string `json:"lastActiveModel,omitempty"`
	ScannedFiles         int    `json:"scannedFiles"`
}

func (s AISessionSummary) TodayTotalTokens() int {
	return s.TodayInputTokens + s.TodayOutputTokens + s.TodayCacheReadTokens
}

type HealthFixAction string

const (
	FixBindClaudeCLI        HealthFixAction = "bindClaudeCLI"
	FixOpenFirewallSettings HealthFixAction = "openFirewallSettings"
	FixLockExitIP           HealthFixAction = "lockExitIP"
	FixEnableKillSwitch     HealthFixAction = "enableKillSwitch"
	FixProbeExitNow         HealthFixAction = "probeExitNow"
	FixOpenProxySettings    HealthFixAction = "openProxySettings"
	FixOpenAppsSettings     HealthFixAction = "openAppsSettings"
	FixOpenKillSwitch       HealthFixAction = "openKillSwitchSettings"
	FixOpenSystemProxy      HealthFixAction = "openSystemProxySettings"
	FixOpenSystemNetwork    HealthFixAction = "openSystemNetworkSettings"
	FixOpenSystemDateTime   HealthFixAction = "openSystemDateTimeSettings"
	FixLaunchProxyApp       HealthFixAction = "launchDetectedProxyApp"
	FixJumpToLeakSessions   HealthFixAction = "jumpToLeakSessions"
	FixJumpToRules          HealthFixAction = "jumpToRules"
	FixPatchNoResolve       HealthFixAction = "patchNoResolve"
)

type HealthCheckItem struct {
	ID              string          `json:"id"`
	Title           string          `json:"title"`
	Detail          string          `json:"detail"`
	Guidance        string          `json:"guidance,omitempty"`
	Points          int             `json:"points"`
	MaxPoints       int             `json:"maxPoints"`
	Passed          bool            `json:"passed"`
	FixTitle        string          `json:"fixTitle,omitempty"`
	FixAction       HealthFixAction `json:"fixAction,omitempty"`
	SecondaryTitle  string          `json:"secondaryTitle,omitempty"`
	SecondaryAction HealthFixAction `json:"secondaryAction,omitempty"`
	IsAdvisory      bool            `json:"isAdvisory,omitempty"`
}

type HealthAuditReport struct {
	Score     int               `json:"score"`
	Items     []HealthCheckItem `json:"items"`
	AuditedAt time.Time         `json:"auditedAt"`
}

type DryRunStepResult struct {
	ID     string `json:"id"`
	Title  string `json:"title"`
	Detail string `json:"detail"`
	Passed bool   `json:"passed"`
}

type DryRunReport struct {
	Steps         []DryRunStepResult `json:"steps"`
	OverallPassed bool               `json:"overallPassed"`
	ExecutedAt    time.Time          `json:"executedAt"`
}

type RuleClientFormat string

const (
	RuleShadowrocket RuleClientFormat = "Shadowrocket"
	RuleClash        RuleClientFormat = "Clash / FlClash / Stash"
	RuleSurge        RuleClientFormat = "Surge"
	RuleQuantumultX  RuleClientFormat = "Quantumult X"
	RuleLoon         RuleClientFormat = "Loon"
	RuleSurfboard    RuleClientFormat = "Surfboard"
	RuleSingBox      RuleClientFormat = "sing-box / V2Ray"
)

func AllRuleFormats() []RuleClientFormat {
	return []RuleClientFormat{
		RuleClash,
		RuleSingBox,
		RuleShadowrocket,
		RuleSurge,
		RuleQuantumultX,
		RuleLoon,
		RuleSurfboard,
	}
}

func (f RuleClientFormat) FileExtension() string {
	switch f {
	case RuleShadowrocket:
		return "module"
	case RuleClash:
		return "yaml"
	case RuleSurge:
		return "sgmodule"
	case RuleQuantumultX:
		return "list"
	case RuleLoon:
		return "plugin"
	case RuleSurfboard:
		return "conf"
	case RuleSingBox:
		return "json"
	default:
		return "txt"
	}
}

type RuleServiceGroup string

const (
	ServiceClaude RuleServiceGroup = "Claude"
	ServiceOpenAI RuleServiceGroup = "OpenAI / ChatGPT"
	ServiceCursor RuleServiceGroup = "Cursor"
	ServiceGrok   RuleServiceGroup = "Grok / xAI"
	ServiceGemini RuleServiceGroup = "Gemini / Antigravity"
)

func AllServiceGroups() []RuleServiceGroup {
	return []RuleServiceGroup{
		ServiceClaude,
		ServiceOpenAI,
		ServiceCursor,
		ServiceGrok,
		ServiceGemini,
	}
}

func FormatSpeed(bps float64) string {
	if bps < 1024 {
		return fmt.Sprintf("%d B/s", int(bps))
	}
	if bps < 1024*1024 {
		return fmt.Sprintf("%.1f KB/s", bps/1024.0)
	}
	return fmt.Sprintf("%.2f MB/s", bps/(1024.0*1024.0))
}

func FormatBytes(b uint64) string {
	v := float64(b)
	if v < 1024 {
		return fmt.Sprintf("%d B", b)
	}
	if v < 1024*1024 {
		return fmt.Sprintf("%.1f KB", v/1024.0)
	}
	if v < 1024*1024*1024 {
		return fmt.Sprintf("%.1f MB", v/(1024.0*1024.0))
	}
	return fmt.Sprintf("%.2f GB", v/(1024.0*1024.0*1024.0))
}

func FormatTokens(count int) string {
	if count < 1000 {
		return fmt.Sprintf("%d", count)
	}
	if float64(count) < 1_000_000 {
		return fmt.Sprintf("%.1fK", float64(count)/1000.0)
	}
	return fmt.Sprintf("%.2fM", float64(count)/1_000_000.0)
}

func CountryFlagEmoji(code string) string {
	c := strings.ToUpper(strings.TrimSpace(code))
	if len(c) != 2 || c[0] < 'A' || c[0] > 'Z' || c[1] < 'A' || c[1] > 'Z' {
		return "🌐"
	}
	r1 := rune(127397 + int(c[0]))
	r2 := rune(127397 + int(c[1]))
	return string([]rune{r1, r2})
}

func ClassifyLatency(ms int) (code, label string) {
	if ms < 250 {
		return "fast", "流畅"
	}
	if ms < 700 {
		return "moderate", "一般"
	}
	return "slow", "偏慢"
}
