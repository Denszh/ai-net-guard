package probe

import (
	"crypto/rand"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"net"
	"net/http"
	"net/http/httptrace"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/classifier"
	"github.com/Denszh/ai-net-guard/windows/internal/config"
	"github.com/Denszh/ai-net-guard/windows/internal/models"
	"github.com/Denszh/ai-net-guard/windows/internal/platform"
)

var commonProxyPorts = []int{
	7897, 7890, 7891, 10808, 10809, 1087, 2080, 20170, 20171, 1080, 1082, 6152, 9090, 12334, 1235,
}

var claudeUnsupportedCountries = map[string]bool{
	"CN": true, "HK": true, "MO": true, "RU": true,
	"KP": true, "IR": true, "SY": true, "CU": true, "BY": true,
}

var datacenterKeywords = []string{
	"amazon", "aws", "google cloud", "microsoft", "azure", "digitalocean",
	"vultr", "linode", "akamai", "ovh", "hetzner", "choopa", "oracle",
	"alibaba", "aliyun", "tencent", "huawei", "cloudflare", "fastly",
	"leaseweb", "contabo", "datacamp", "m247", "hosting", "datacenter",
	"data center", "cloud", "vps", "colo", "server",
}

func CheckTCPPort(host string, port int, timeoutMs int) bool {
	if port <= 0 || port > 65535 {
		return false
	}
	if host == "" {
		host = "127.0.0.1"
	}
	if timeoutMs <= 0 {
		timeoutMs = 250
	}
	addr := net.JoinHostPort(host, strconv.Itoa(port))
	conn, err := net.DialTimeout("tcp", addr, time.Duration(timeoutMs)*time.Millisecond)
	if err != nil {
		return false
	}
	_ = conn.Close()
	return true
}

func DetectActiveProxy(settings models.AppSettings) (host string, port int, open bool, source, appName, appPath string) {
	skipPort := settings.GuardProxyPort
	if !settings.AutoDetectProxy {
		if settings.ProxyPort == skipPort && skipPort > 0 {
			return settings.ProxyHost, settings.ProxyPort, false, "上游端口与安全闸门端口冲突", "", ""
		}
		isOpen := CheckTCPPort(settings.ProxyHost, settings.ProxyPort, 250)
		if isOpen {
			lName, lPath, _ := platform.IdentifyListener(settings.ProxyPort)
			if lName == "" {
				lName = strconv.Itoa(settings.ProxyPort)
			}
			return settings.ProxyHost, settings.ProxyPort, true, fmt.Sprintf("手动 (%s)", lName), lName, lPath
		}
		return settings.ProxyHost, settings.ProxyPort, false, fmt.Sprintf("手动 %d 离线", settings.ProxyPort), "", ""
	}

	sys := platform.ReadSystemProxy()
	if sys.Enabled {
		if sys.HTTPPort > 0 && sys.HTTPPort != skipPort && CheckTCPPort(sys.HTTPHost, sys.HTTPPort, 250) {
			lName, lPath, _ := platform.IdentifyListener(sys.HTTPPort)
			proc := lName
			if proc == "" {
				proc = "系统代理"
			}
			return sys.HTTPHost, sys.HTTPPort, true, "系统代理 · " + proc, lName, lPath
		}
		if sys.SOCKSPort > 0 && sys.SOCKSPort != skipPort && CheckTCPPort(sys.SOCKSHost, sys.SOCKSPort, 250) {
			lName, lPath, _ := platform.IdentifyListener(sys.SOCKSPort)
			proc := lName
			if proc == "" {
				proc = "系统 SOCKS"
			}
			return sys.SOCKSHost, sys.SOCKSPort, true, "系统代理 · " + proc, lName, lPath
		}
	}

	seen := map[int]bool{}
	var candidates []int
	if settings.ProxyPort > 0 && settings.ProxyPort != skipPort {
		candidates = append(candidates, settings.ProxyPort)
		seen[settings.ProxyPort] = true
	}
	for _, p := range commonProxyPorts {
		if p != skipPort && !seen[p] {
			seen[p] = true
			candidates = append(candidates, p)
		}
	}
	for _, p := range candidates {
		if CheckTCPPort("127.0.0.1", p, 200) {
			lName, lPath, _ := platform.IdentifyListener(p)
			proc := lName
			if proc == "" {
				proc = "本地端口"
			}
			return "127.0.0.1", p, true, "自动发现 · " + proc, lName, lPath
		}
	}

	return settings.ProxyHost, settings.ProxyPort, false, "未检测到本地代理", "", ""
}

func CollectTunnelHealth(settings models.AppSettings) models.TunnelHealth {
	host, port, open, src, appName, appPath := DetectActiveProxy(settings)
	health := models.TunnelHealth{
		DetectedProxyHost:    host,
		DetectedProxyPort:    port,
		DetectedProxySource:  src,
		ProxyPortOpen:        open,
		DetectedProxyAppName: appName,
		DetectedProxyAppPath: appPath,
		ShadowrocketIPs:      map[string]bool{},
		ATrustIPs:            map[string]bool{},
		TailscaleIPs:         map[string]bool{},
	}

	platform.CollectTunnels(&health)

	if health.DetectedProxyAppPath == "" && health.ShadowrocketTunnelUp {
		if n, p, ok := platform.DetectedAnyProxyApp(); ok {
			health.DetectedProxyAppPath = p
			if health.DetectedProxyAppName == "" {
				health.DetectedProxyAppName = n
			}
		}
	}

	if !health.ProxyPortOpen && health.ShadowrocketTunnelUp {
		iface := strings.TrimSpace(health.ShadowrocketIface)
		if iface == "" {
			iface = "TUN"
		}
		if health.DetectedProxyAppName != "" {
			health.DetectedProxySource = fmt.Sprintf("纯 TUN 隧道 · %s (%s)", health.DetectedProxyAppName, iface)
		} else {
			health.DetectedProxySource = fmt.Sprintf("纯 TUN 隧道 · %s", iface)
		}
	}

	boundUpstream, baseURL := config.CheckClaudeCLISettings(port)
	boundGuard := false
	if settings.GuardProxyPort > 0 {
		if b, u := config.CheckClaudeCLISettings(settings.GuardProxyPort); b {
			boundGuard = true
			if baseURL == "" {
				baseURL = u
			}
		}
	}
	health.ClaudeSettingsBound = boundUpstream || boundGuard
	health.ClaudeBoundToGuardProxy = boundGuard
	health.ClaudeBaseURL = baseURL
	return health
}

func CollectConnections(
	pidToAppID map[int32]string,
	pidToName map[int32]string,
	proxyHost string,
	proxyPort int,
	health models.TunnelHealth,
	customProxyByApp map[string]struct {
		Host string
		Port int
	},
) map[string][]models.ConnectionRecord {
	if len(pidToAppID) == 0 {
		return map[string][]models.ConnectionRecord{}
	}
	pidSet := make(map[int32]bool, len(pidToAppID))
	for pid := range pidToAppID {
		pidSet[pid] = true
	}

	rawSockets := platform.CollectSockets(pidSet)
	byApp := map[string][]models.ConnectionRecord{}
	seenIDs := map[string]bool{}

	for _, s := range rawSockets {
		if s.State == "LISTEN" {
			continue
		}
		appID, ok := pidToAppID[s.PID]
		if !ok {
			continue
		}
		effHost, effPort := proxyHost, proxyPort
		if custom, ok := customProxyByApp[appID]; ok {
			effHost, effPort = custom.Host, custom.Port
		}
		rk := classifier.Classify(s.LocalIP, s.RemoteIP, s.RemotePort, effHost, effPort, health)
		if rk == "" {
			continue
		}

		recID := fmt.Sprintf("%d-%s-%s:%d-%s:%d", s.PID, s.Proto, s.LocalIP, s.LocalPort, s.RemoteIP, s.RemotePort)
		if seenIDs[recID] {
			continue
		}
		seenIDs[recID] = true

		procName := pidToName[s.PID]
		if procName == "" {
			procName = fmt.Sprintf("pid-%d", s.PID)
		}
		isWebRTC := classifier.IsWebRTCLeakConnection(s.Proto, s.RemotePort, rk)
		state := s.State
		if state == "" {
			state = s.Proto
		}

		byApp[appID] = append(byApp[appID], models.ConnectionRecord{
			ID:           recID,
			PID:          s.PID,
			ProcessName:  procName,
			Proto:        s.Proto,
			LocalIP:      s.LocalIP,
			LocalPort:    s.LocalPort,
			RemoteIP:     s.RemoteIP,
			RemotePort:   s.RemotePort,
			State:        state,
			RouteKind:    rk,
			IsWebRTCLeak: isWebRTC,
		})
	}
	return byApp
}

func ComputeEffectiveLatencyMs(pretransferSec, startTransferSec, totalSec *float64) *int {
	if pretransferSec != nil && startTransferSec != nil && *startTransferSec > *pretransferSec {
		ms := int(math.Round((*startTransferSec - *pretransferSec) * 1000.0))
		if ms < 1 {
			ms = 1
		}
		return &ms
	}
	if totalSec != nil && *totalSec > 0 {
		ms := int(math.Round(*totalSec * 1000.0))
		if ms < 1 {
			ms = 1
		}
		return &ms
	}
	return nil
}

func newProxiedClient(proxyHost string, proxyPort int, timeout time.Duration) *http.Client {
	transport := &http.Transport{
		DisableKeepAlives: true,
	}
	if proxyHost != "" && proxyPort > 0 {
		pURL := &url.URL{
			Scheme: "http",
			Host:   net.JoinHostPort(proxyHost, strconv.Itoa(proxyPort)),
		}
		transport.Proxy = http.ProxyURL(pURL)
	}
	return &http.Client{
		Transport: transport,
		Timeout:   timeout,
	}
}

func ProbeExitIP(targetName, rawURL, proxyHost string, proxyPort int, expectedIP, expectedCountry string) models.ExitProbeResult {
	return ProbeExitIPWithTimeout(targetName, rawURL, proxyHost, proxyPort, expectedIP, expectedCountry, 6*time.Second)
}

func ProbeExitIPWithTimeout(targetName, rawURL, proxyHost string, proxyPort int, expectedIP, expectedCountry string, timeout time.Duration) models.ExitProbeResult {
	now := time.Now()
	if rawURL == "" {
		rawURL = "https://1.1.1.1/cdn-cgi/trace"
	}
	if !strings.Contains(rawURL, "://") {
		rawURL = "https://" + rawURL
	}
	if timeout <= 0 {
		timeout = 6 * time.Second
	}

	req, err := http.NewRequest(http.MethodGet, rawURL, nil)
	if err != nil {
		return models.ExitProbeResult{TargetName: targetName, Error: err.Error(), CheckedAt: now}
	}
	req.Header.Set("User-Agent", "AINetGuard/1.3")

	var startTime = time.Now()
	var wroteReqTime, firstByteTime time.Time
	trace := &httptrace.ClientTrace{
		WroteRequest: func(_ httptrace.WroteRequestInfo) {
			wroteReqTime = time.Now()
		},
		GotFirstResponseByte: func() {
			firstByteTime = time.Now()
		},
	}
	req = req.WithContext(httptrace.WithClientTrace(req.Context(), trace))

	client := newProxiedClient(proxyHost, proxyPort, timeout)
	resp, err := client.Do(req)
	if err != nil {
		var matches *bool
		if expectedIP != "" || expectedCountry != "" {
			f := false
			matches = &f
		}
		errMsg := fmt.Sprintf("代理端口 %d 未响应（%v）", proxyPort, err)
		if proxyHost == "" || proxyPort <= 0 {
			errMsg = fmt.Sprintf("TUN 虚拟隧道未响应（%v）", err)
		}
		return models.ExitProbeResult{
			TargetName:      targetName,
			Error:           errMsg,
			CheckedAt:       now,
			MatchesExpected: matches,
		}
	}
	defer resp.Body.Close()

	bodyBytes, _ := io.ReadAll(io.LimitReader(resp.Body, 32*1024))
	totalDur := time.Since(startTime).Seconds()

	var preSec, startSec *float64
	if !wroteReqTime.IsZero() && !firstByteTime.IsZero() {
		p := wroteReqTime.Sub(startTime).Seconds()
		s := firstByteTime.Sub(startTime).Seconds()
		preSec = &p
		startSec = &s
	}
	latencyMs := ComputeEffectiveLatencyMs(preSec, startSec, &totalDur)

	var ip, loc, colo string
	for _, line := range strings.Split(string(bodyBytes), "\n") {
		l := strings.TrimSpace(line)
		switch {
		case strings.HasPrefix(l, "ip="):
			ip = strings.TrimPrefix(l, "ip=")
		case strings.HasPrefix(l, "loc="):
			loc = strings.TrimPrefix(l, "loc=")
		case strings.HasPrefix(l, "colo="):
			colo = strings.TrimPrefix(l, "colo=")
		}
	}

	if ip == "" {
		var matches *bool
		if expectedIP != "" || expectedCountry != "" {
			f := false
			matches = &f
		}
		errMsg := fmt.Sprintf("代理端口 %d 返回异常响应 (HTTP %d)", proxyPort, resp.StatusCode)
		if proxyHost == "" || proxyPort <= 0 {
			errMsg = fmt.Sprintf("TUN 虚拟隧道返回异常响应 (HTTP %d)", resp.StatusCode)
		}
		return models.ExitProbeResult{
			TargetName:      targetName,
			Error:           errMsg,
			CheckedAt:       now,
			MatchesExpected: matches,
		}
	}

	var matches *bool
	if expectedIP != "" {
		countryOk := expectedCountry == "" || strings.EqualFold(loc, expectedCountry)
		ok := (ip == expectedIP) && countryOk
		matches = &ok
	} else if expectedCountry != "" {
		ok := strings.EqualFold(loc, expectedCountry)
		matches = &ok
	}

	return models.ExitProbeResult{
		TargetName:      targetName,
		IP:              ip,
		Country:         loc,
		Colo:            colo,
		LatencyMs:       latencyMs,
		CheckedAt:       now,
		MatchesExpected: matches,
	}
}

func ClassifyExitIPQuality(ip, country, city, org, isp, asn string) models.ExitIPQuality {
	upperCountry := strings.ToUpper(strings.TrimSpace(country))
	unsupported := upperCountry != "" && claudeUnsupportedCountries[upperCountry]
	combined := strings.ToLower(org + " " + isp)
	isDC := false
	for _, kw := range datacenterKeywords {
		if strings.Contains(combined, kw) {
			isDC = true
			break
		}
	}

	var verdict, hint string
	if unsupported {
		verdict = fmt.Sprintf("不支持地区 (%s)", upperCountry)
		hint = fmt.Sprintf("当前出口地区 %s 不在 Claude 支持范围内，请先在代理客户端切换为美/日/英/新等支持的静态住宅或 ISP 节点。", upperCountry)
	} else if isDC {
		verdict = "疑似机房/云厂商 IP（高风控）"
		label := org
		if label == "" {
			label = isp
		}
		hint = fmt.Sprintf("检测到 ASN/ISP 属于数据中心（%s），高频使用易触发 Claude 风控或封号，强烈建议切换静态 ISP / 住宅 IP。", label)
	} else {
		verdict = "住宅 / 静态 ISP 出口（适合 Claude）"
	}

	return models.ExitIPQuality{
		IP:                     ip,
		Country:                upperCountry,
		City:                   city,
		Org:                    org,
		ISP:                    isp,
		ASN:                    asn,
		IsHostingDatacenter:    isDC,
		IsUnsupportedForClaude: unsupported,
		Verdict:                verdict,
		RiskHint:               hint,
	}
}

func ProbeExitIPQuality(proxyHost string, proxyPort int) *models.ExitIPQuality {
	client := newProxiedClient(proxyHost, proxyPort, 6*time.Second)

	// Primary: ipwho.is
	if resp, err := client.Get("https://ipwho.is/"); err == nil {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
		_ = resp.Body.Close()
		var obj map[string]any
		if json.Unmarshal(body, &obj) == nil {
			success, hasSuccess := obj["success"].(bool)
			ip, _ := obj["ip"].(string)
			if (!hasSuccess || success) && ip != "" {
				country, _ := obj["country_code"].(string)
				city, _ := obj["city"].(string)
				conn, _ := obj["connection"].(map[string]any)
				org, _ := conn["org"].(string)
				isp, _ := conn["isp"].(string)
				asn := ""
				switch v := conn["asn"].(type) {
				case float64:
					asn = fmt.Sprintf("AS%d", int(v))
				case string:
					asn = v
				}
				q := ClassifyExitIPQuality(ip, country, city, org, isp, asn)
				return &q
			}
		}
	}

	// Fallback: ipinfo.io/json
	if resp, err := client.Get("https://ipinfo.io/json"); err == nil {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
		_ = resp.Body.Close()
		var obj map[string]any
		if json.Unmarshal(body, &obj) == nil {
			if ip, _ := obj["ip"].(string); ip != "" {
				country, _ := obj["country"].(string)
				city, _ := obj["city"].(string)
				org, _ := obj["org"].(string)
				asn := ""
				if strings.HasPrefix(org, "AS") {
					if idx := strings.IndexByte(org, ' '); idx > 0 {
						asn = org[:idx]
					}
				}
				q := ClassifyExitIPQuality(ip, country, city, org, org, asn)
				return &q
			}
		}
	}

	return nil
}

func ProbeWebRTCLeak(knownProxyExitIPs map[string]bool, activeLeakApps []string) models.WebRTCProbeResult {
	now := time.Now()
	servers := []struct {
		host string
		port int
	}{
		{"stun.cloudflare.com", 3478},
		{"stun.l.google.com", 19302},
	}

	var stunIP, usedServer string
	for _, s := range servers {
		if ip := querySTUNPublicIPv4(s.host, s.port, 1500*time.Millisecond); ip != "" {
			stunIP = ip
			usedServer = fmt.Sprintf("%s:%d", s.host, s.port)
			break
		}
	}

	if len(activeLeakApps) > 0 {
		ipNote := ""
		if stunIP != "" {
			ipNote = " · STUN 暴露 " + stunIP
		}
		return models.WebRTCProbeResult{
			Status:         models.WebRTCLeaked,
			StunExposedIP:  stunIP,
			StunServer:     usedServer,
			ActiveLeakApps: activeLeakApps,
			Detail:         fmt.Sprintf("检测到应用直连 WebRTC/UDP：%s%s", strings.Join(activeLeakApps, "、"), ipNote),
			CheckedAt:      now,
		}
	}

	if stunIP != "" {
		matchesProxy := len(knownProxyExitIPs) == 0 || knownProxyExitIPs[stunIP]
		if matchesProxy {
			return models.WebRTCProbeResult{
				Status:         models.WebRTCSafeProtected,
				StunExposedIP:  stunIP,
				StunServer:     usedServer,
				ActiveLeakApps: []string{},
				Detail:         fmt.Sprintf("WebRTC STUN 出口与代理一致 (%s)", stunIP),
				CheckedAt:      now,
			}
		}
		return models.WebRTCProbeResult{
			Status:         models.WebRTCLeaked,
			StunExposedIP:  stunIP,
			StunServer:     usedServer,
			ActiveLeakApps: []string{},
			Detail:         fmt.Sprintf("WebRTC STUN 暴露公网 IP %s（与代理出口不一致）", stunIP),
			CheckedAt:      now,
		}
	}

	return models.WebRTCProbeResult{
		Status:         models.WebRTCSafeBlocked,
		ActiveLeakApps: []string{},
		Detail:         "公网 UDP STUN 已阻断，无 WebRTC 泄漏",
		CheckedAt:      now,
	}
}

func querySTUNPublicIPv4(host string, port int, timeout time.Duration) string {
	addr := net.JoinHostPort(host, strconv.Itoa(port))
	conn, err := net.DialTimeout("udp4", addr, timeout)
	if err != nil {
		return ""
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(timeout))

	tx := make([]byte, 12)
	_, _ = rand.Read(tx)
	req := classifier.BuildSTUNBindingRequest(tx)
	if _, err := conn.Write(req); err != nil {
		return ""
	}

	buf := make([]byte, 1024)
	n, err := conn.Read(buf)
	if err != nil || n < 20 {
		return ""
	}
	return classifier.ParseSTUNBindingResponse(buf[:n], tx)
}
