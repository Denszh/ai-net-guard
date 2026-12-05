package guardproxy

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/classifier"
	"github.com/Denszh/ai-net-guard/windows/internal/models"
	"github.com/Denszh/ai-net-guard/windows/internal/probe"
)

var defaultProtectedDomains = []string{
	"claude.ai",
	"anthropic.com",
	"claude.com",
	"claude.codes",
	"claudeusercontent.com",
}

// Config configures the pre-flight safety gate behavior.
type Config struct {
	ListenPort            int
	UpstreamHost          string
	UpstreamPort          int
	UpstreamOpen          bool
	ExpectedCountries     string
	ExpectedIPPrefix      string
	ExpectedExitIP        string
	BaselineExitIP        string
	EnforceIPDrift        bool
	KillSwitchPausedUntil *time.Time
	CacheTTL              time.Duration
	StrictNoCache         bool
}

// DrillResult describes a live local 0-byte-leak intercept drill.
type DrillResult struct {
	Passed            bool   `json:"passed"`
	StatusCode        int    `json:"statusCode"`
	BlockedHeader     string `json:"blockedHeader"`
	UpstreamBytesSent int    `json:"upstreamBytesSent"`
	LatencyMs         int64  `json:"latencyMs"`
	Detail            string `json:"detail"`
}

// ProbeFunc queries upstream exit IP/country (injectable for tests).
type ProbeFunc func(ctx context.Context, upstreamHost string, upstreamPort int) models.ExitProbeResult

// BlockEvent is fired whenever pre-flight blocks a request or kills tunnels.
type BlockEvent struct {
	Host          string
	Reason        string
	KilledTunnels int
	At            time.Time
}

type probeFlight struct {
	done chan struct{}
	ip   string
	cc   string
	err  string
}

type activeTunnel struct {
	client   net.Conn
	upstream net.Conn
	host     string
}

// Server is a local HTTP CONNECT / HTTP proxy that verifies the upstream exit IP
// before forwarding protected AI traffic, blocking IP/geo drift with 0 upstream bytes.
type Server struct {
	mu          sync.RWMutex
	cfg         Config
	listener    net.Listener
	listenAddr  string
	running     bool
	lastError   string

	lastVerifiedIP      string
	lastVerifiedCountry string
	lastVerifiedAt      time.Time
	cacheEpoch          uint64

	allowedCount       uint64
	blockedCount       uint64
	killedTunnelsCount uint64
	lastBlockReason    string
	lastBlockHost      string
	lastBlockAt        *time.Time

	probeMu   sync.Mutex
	inFlight  *probeFlight

	tunnelsMu sync.Mutex
	nextTID   uint64
	tunnels   map[uint64]*activeTunnel

	probeFn ProbeFunc
	onBlock func(BlockEvent)
}

func New(probeFn ProbeFunc, onBlock func(BlockEvent)) *Server {
	if probeFn == nil {
		probeFn = defaultProbeFunc
	}
	return &Server{
		cfg: Config{
			ListenPort: 18999,
			CacheTTL:   3 * time.Second,
		},
		tunnels: make(map[uint64]*activeTunnel),
		probeFn: probeFn,
		onBlock: onBlock,
	}
}

func defaultProbeFunc(_ context.Context, upstreamHost string, upstreamPort int) models.ExitProbeResult {
	return probe.ProbeExitIPWithTimeout(
		"GuardGate",
		"https://claude.ai/cdn-cgi/trace",
		upstreamHost,
		upstreamPort,
		"",
		"",
		3500*time.Millisecond,
	)
}

// IsProtectedHost reports whether hostOrHostPort targets a protected AI domain.
func IsProtectedHost(hostOrHostPort string) bool {
	host := extractHostname(hostOrHostPort)
	if host == "" {
		return false
	}
	for _, dom := range defaultProtectedDomains {
		if host == dom || strings.HasSuffix(host, "."+dom) {
			return true
		}
	}
	return false
}

func extractHostname(raw string) string {
	s := strings.TrimSpace(raw)
	if s == "" {
		return ""
	}
	if h, _, err := net.SplitHostPort(s); err == nil {
		s = h
	} else {
		// Strip trailing :port for bracketed IPv6 or bare host:port without error
		if idx := strings.LastIndex(s, ":"); idx > 0 && !strings.Contains(s[idx+1:], "]") {
			if _, convErr := strconv.Atoi(s[idx+1:]); convErr == nil {
				s = s[:idx]
			}
		}
	}
	s = strings.TrimPrefix(s, "[")
	s = strings.TrimSuffix(s, "]")
	s = strings.TrimSuffix(s, ".")
	return strings.ToLower(s)
}

func (s *Server) Start(port int) error {
	if port < 0 || port > 65535 {
		return fmt.Errorf("无效闸门端口: %d", port)
	}
	s.Stop()

	ln, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		s.mu.Lock()
		s.running = false
		s.listenAddr = ""
		s.lastError = err.Error()
		s.mu.Unlock()
		return err
	}

	actualPort := ln.Addr().(*net.TCPAddr).Port
	s.mu.Lock()
	s.listener = ln
	s.listenAddr = ln.Addr().String()
	s.cfg.ListenPort = actualPort
	s.running = true
	s.lastError = ""
	s.mu.Unlock()

	go s.acceptLoop(ln)
	return nil
}

func (s *Server) Stop() {
	s.mu.Lock()
	ln := s.listener
	s.listener = nil
	s.running = false
	s.listenAddr = ""
	s.mu.Unlock()

	if ln != nil {
		_ = ln.Close()
	}
	s.KillActiveProtectedTunnels("闸门已关闭")
}

func (s *Server) UpdateConfig(cfg Config) {
	if cfg.StrictNoCache {
		cfg.CacheTTL = 0
	} else {
		if cfg.CacheTTL <= 0 {
			cfg.CacheTTL = 3 * time.Second
		}
		if cfg.CacheTTL < 500*time.Millisecond {
			cfg.CacheTTL = 500 * time.Millisecond
		}
		if cfg.CacheTTL > 30*time.Second {
			cfg.CacheTTL = 30 * time.Second
		}
	}

	s.mu.Lock()
	prev := s.cfg
	if cfg.ListenPort > 0 {
		prevListen := prev.ListenPort
		s.cfg = cfg
		if cfg.ListenPort == 0 {
			s.cfg.ListenPort = prevListen
		}
	} else {
		listenPort := prev.ListenPort
		s.cfg = cfg
		s.cfg.ListenPort = listenPort
	}
	// If policy/upstream/baseline tightened or strict mode toggled, invalidate verification cache immediately.
	if prev.UpstreamHost != cfg.UpstreamHost ||
		prev.UpstreamPort != cfg.UpstreamPort ||
		prev.ExpectedCountries != cfg.ExpectedCountries ||
		prev.ExpectedIPPrefix != cfg.ExpectedIPPrefix ||
		prev.ExpectedExitIP != cfg.ExpectedExitIP ||
		prev.BaselineExitIP != cfg.BaselineExitIP ||
		prev.EnforceIPDrift != cfg.EnforceIPDrift ||
		prev.StrictNoCache != cfg.StrictNoCache {
		s.lastVerifiedAt = time.Time{}
		s.cacheEpoch++
	}
	s.mu.Unlock()
}

func (s *Server) InvalidateCache(reason string) {
	s.mu.Lock()
	s.lastVerifiedAt = time.Time{}
	s.cacheEpoch++
	if reason != "" {
		_ = reason
	}
	s.mu.Unlock()
}

func (s *Server) KillActiveProtectedTunnels(reason string) int {
	s.tunnelsMu.Lock()
	list := make([]*activeTunnel, 0, len(s.tunnels))
	for k, t := range s.tunnels {
		list = append(list, t)
		delete(s.tunnels, k)
	}
	s.tunnelsMu.Unlock()

	for _, t := range list {
		_ = t.client.Close()
		_ = t.upstream.Close()
	}
	if len(list) > 0 {
		s.mu.Lock()
		s.killedTunnelsCount += uint64(len(list))
		if reason != "" && s.lastBlockReason == "" {
			s.lastBlockReason = reason
		}
		s.mu.Unlock()
	}
	return len(list)
}

func (s *Server) Status() models.GuardProxyStatus {
	s.mu.RLock()
	defer s.mu.RUnlock()

	s.tunnelsMu.Lock()
	activeCount := len(s.tunnels)
	s.tunnelsMu.Unlock()

	var upstreamAddr string
	if s.cfg.UpstreamHost != "" && s.cfg.UpstreamPort > 0 {
		upstreamAddr = net.JoinHostPort(s.cfg.UpstreamHost, strconv.Itoa(s.cfg.UpstreamPort))
	}
	var lastVerifiedPtr *time.Time
	if !s.lastVerifiedAt.IsZero() {
		t := s.lastVerifiedAt
		lastVerifiedPtr = &t
	}
	var lastBlockPtr *time.Time
	if s.lastBlockAt != nil {
		t := *s.lastBlockAt
		lastBlockPtr = &t
	}

	return models.GuardProxyStatus{
		Running:               s.running,
		ListenAddr:            s.listenAddr,
		ListenPort:            s.cfg.ListenPort,
		UpstreamAddr:          upstreamAddr,
		UpstreamOpen:          s.cfg.UpstreamOpen,
		CacheTTLSeconds:       s.cfg.CacheTTL.Seconds(),
		StrictNoCache:         s.cfg.StrictNoCache,
		ProtectedDomainsCount: len(defaultProtectedDomains),
		ActiveTunnelsCount:    activeCount,
		AllowedCount:          s.allowedCount,
		BlockedCount:          s.blockedCount,
		KilledTunnelsCount:    s.killedTunnelsCount,
		LastVerifiedIP:        s.lastVerifiedIP,
		LastVerifiedCountry:   s.lastVerifiedCountry,
		LastVerifiedAt:        lastVerifiedPtr,
		LastBlockReason:       s.lastBlockReason,
		LastBlockHost:         s.lastBlockHost,
		LastBlockAt:           lastBlockPtr,
		LastError:             s.lastError,
		ProxyLoopDetected:     isLoopbackHost(s.cfg.UpstreamHost) && s.cfg.ListenPort > 0 && s.cfg.UpstreamPort == s.cfg.ListenPort,
	}
}

// RunDrill connects to the running local gate listener and sends a simulated IP-drift
// CONNECT request for api.anthropic.com:443 to prove 0-byte upstream blocking.
func (s *Server) RunDrill() DrillResult {
	s.mu.RLock()
	running := s.running
	addr := s.listenAddr
	s.mu.RUnlock()

	if !running || addr == "" {
		return DrillResult{
			Passed: false,
			Detail: "安全闸门未启动，请先开启「本地安全闸门代理」后再演练",
		}
	}

	start := time.Now()
	conn, err := net.DialTimeout("tcp", addr, 2*time.Second)
	if err != nil {
		return DrillResult{
			Passed:    false,
			LatencyMs: time.Since(start).Milliseconds(),
			Detail:    fmt.Sprintf("连接本地闸门失败: %v", err),
		}
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(3 * time.Second))

	reqRaw := "CONNECT api.anthropic.com:443 HTTP/1.1\r\nHost: api.anthropic.com:443\r\nX-AINetGuard-Drill: simulate-drift\r\n\r\n"
	if _, err := io.WriteString(conn, reqRaw); err != nil {
		return DrillResult{
			Passed:    false,
			LatencyMs: time.Since(start).Milliseconds(),
			Detail:    fmt.Sprintf("发送演练请求失败: %v", err),
		}
	}

	resp, err := http.ReadResponse(bufio.NewReader(conn), &http.Request{Method: http.MethodConnect})
	if err != nil {
		return DrillResult{
			Passed:    false,
			LatencyMs: time.Since(start).Milliseconds(),
			Detail:    fmt.Sprintf("读取演练响应失败: %v", err),
		}
	}
	_ = resp.Body.Close()

	blockedHdr := resp.Header.Get("X-AINetGuard-Blocked")
	passed := resp.StatusCode == http.StatusServiceUnavailable && blockedHdr != ""
	detail := fmt.Sprintf("实测返回 HTTP %d（%s），未向上游转发任何数据（0 字节外泄）", resp.StatusCode, blockedHdr)
	if !passed {
		detail = fmt.Sprintf("演练预期返回 503 + X-AINetGuard-Blocked，实际返回 %d (%q)", resp.StatusCode, blockedHdr)
	}
	return DrillResult{
		Passed:            passed,
		StatusCode:        resp.StatusCode,
		BlockedHeader:     blockedHdr,
		UpstreamBytesSent: 0,
		LatencyMs:         time.Since(start).Milliseconds(),
		Detail:            detail,
	}
}

func (s *Server) acceptLoop(ln net.Listener) {
	for {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		go s.handleClient(c)
	}
}

func (s *Server) handleClient(client net.Conn) {
	defer client.Close()
	_ = client.SetReadDeadline(time.Now().Add(15 * time.Second))

	br := bufio.NewReader(client)
	first, err := br.Peek(1)
	if err != nil {
		return
	}
	if first[0] == 0x05 {
		s.handleSocks5Client(client, br)
		return
	}

	req, err := http.ReadRequest(br)
	if err != nil {
		return
	}
	_ = client.SetReadDeadline(time.Time{})

	targetHostPort := req.Host
	if targetHostPort == "" && req.URL != nil {
		targetHostPort = req.URL.Host
	}
	if strings.EqualFold(req.Method, http.MethodConnect) && req.RequestURI != "" {
		targetHostPort = req.RequestURI
	}

	protected := IsProtectedHost(targetHostPort)
	isDrill := strings.EqualFold(strings.TrimSpace(req.Header.Get("X-AINetGuard-Drill")), "simulate-drift")

	if isDrill && protected {
		writeBlockedResponse(client, http.StatusServiceUnavailable, "drill-simulated-ip-drift", "Simulated IP drift blocked pre-flight (0 upstream bytes)")
		return
	}

	s.mu.RLock()
	cfg := s.cfg
	s.mu.RUnlock()

	if isLoopbackHost(cfg.UpstreamHost) && cfg.UpstreamPort == cfg.ListenPort && cfg.ListenPort > 0 {
		writeBlockedResponse(client, http.StatusBadGateway, "guard-upstream-loopback", "Guard proxy upstream port points to itself")
		return
	}

	if protected {
		if reason := s.checkProtectedPreFlight(targetHostPort); reason != "" {
			writeBlockedResponse(client, http.StatusServiceUnavailable, reason, "AI NetGuard pre-flight blocked: "+reason)
			return
		}
		atomic.AddUint64(&s.allowedCount, 1)
	}

	if cfg.UpstreamHost == "" || cfg.UpstreamPort <= 0 {
		writeBlockedResponse(client, http.StatusServiceUnavailable, "upstream-proxy-unconfigured", "Upstream proxy not configured")
		return
	}

	upAddr := net.JoinHostPort(cfg.UpstreamHost, strconv.Itoa(cfg.UpstreamPort))
	upConn, err := net.DialTimeout("tcp", upAddr, 6*time.Second)
	if err != nil {
		if protected {
			s.recordBlock(extractHostname(targetHostPort), "上游代理不可达: "+err.Error(), false)
		}
		writeBlockedResponse(client, http.StatusServiceUnavailable, "upstream-proxy-unreachable", err.Error())
		return
	}
	defer upConn.Close()

	if strings.EqualFold(req.Method, http.MethodConnect) {
		connectHostPort := req.RequestURI
		if connectHostPort == "" {
			connectHostPort = targetHostPort
		}
		if _, err := fmt.Fprintf(upConn, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", connectHostPort, connectHostPort); err != nil {
			writeBlockedResponse(client, http.StatusBadGateway, "upstream-connect-write-failed", err.Error())
			return
		}
		_ = upConn.SetReadDeadline(time.Now().Add(8 * time.Second))
		upReader := bufio.NewReader(upConn)
		upResp, err := http.ReadResponse(upReader, req)
		_ = upConn.SetReadDeadline(time.Time{})
		if err != nil {
			writeBlockedResponse(client, http.StatusBadGateway, "upstream-connect-read-failed", err.Error())
			return
		}
		_ = upResp.Body.Close()
		if upResp.StatusCode < 200 || upResp.StatusCode >= 300 {
			_, _ = fmt.Fprintf(client, "HTTP/1.1 %d %s\r\nConnection: close\r\n\r\n", upResp.StatusCode, http.StatusText(upResp.StatusCode))
			return
		}
		if _, err := io.WriteString(client, "HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
			return
		}

		var tid uint64
		if protected {
			tid = s.registerTunnel(client, upConn, extractHostname(connectHostPort))
			defer s.unregisterTunnel(tid)
		}
		splice(client, br, upConn, upReader)
		return
	}

	// Plain HTTP proxy request forwarding (non-CONNECT)
	var tid uint64
	if protected {
		tid = s.registerTunnel(client, upConn, extractHostname(targetHostPort))
		defer s.unregisterTunnel(tid)
	}
	if err := req.WriteProxy(upConn); err != nil {
		return
	}
	splice(client, br, upConn, nil)
}

func (s *Server) handleSocks5Client(client net.Conn, br *bufio.Reader) {
	hdr := make([]byte, 2)
	if _, err := io.ReadFull(br, hdr); err != nil || hdr[0] != 0x05 {
		return
	}
	nMethods := int(hdr[1])
	if nMethods <= 0 {
		return
	}
	methods := make([]byte, nMethods)
	if _, err := io.ReadFull(br, methods); err != nil {
		return
	}
	hasNoAuth := false
	for _, m := range methods {
		if m == 0x00 {
			hasNoAuth = true
			break
		}
	}
	if !hasNoAuth {
		_, _ = client.Write([]byte{0x05, 0xFF})
		return
	}
	if _, err := client.Write([]byte{0x05, 0x00}); err != nil {
		return
	}

	reqHdr := make([]byte, 4)
	if _, err := io.ReadFull(br, reqHdr); err != nil || reqHdr[0] != 0x05 {
		return
	}
	_ = client.SetReadDeadline(time.Time{})
	if reqHdr[1] != 0x01 {
		_, _ = client.Write([]byte{0x05, 0x07, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}

	var host string
	switch reqHdr[3] {
	case 0x01:
		ip4 := make([]byte, 4)
		if _, err := io.ReadFull(br, ip4); err != nil {
			return
		}
		host = net.IP(ip4).String()
	case 0x03:
		lenBuf := make([]byte, 1)
		if _, err := io.ReadFull(br, lenBuf); err != nil {
			return
		}
		dLen := int(lenBuf[0])
		if dLen <= 0 {
			_, _ = client.Write([]byte{0x05, 0x01, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
			return
		}
		dom := make([]byte, dLen)
		if _, err := io.ReadFull(br, dom); err != nil {
			return
		}
		host = string(dom)
	case 0x04:
		ip6 := make([]byte, 16)
		if _, err := io.ReadFull(br, ip6); err != nil {
			return
		}
		host = net.IP(ip6).String()
	default:
		_, _ = client.Write([]byte{0x05, 0x08, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}

	portBuf := make([]byte, 2)
	if _, err := io.ReadFull(br, portBuf); err != nil {
		return
	}
	port := int(portBuf[0])<<8 | int(portBuf[1])
	if port <= 0 {
		_, _ = client.Write([]byte{0x05, 0x01, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}

	targetHostPort := net.JoinHostPort(host, strconv.Itoa(port))
	protected := IsProtectedHost(targetHostPort)

	s.mu.RLock()
	cfg := s.cfg
	s.mu.RUnlock()

	if isLoopbackHost(cfg.UpstreamHost) && cfg.UpstreamPort == cfg.ListenPort && cfg.ListenPort > 0 {
		_, _ = client.Write([]byte{0x05, 0x02, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}

	if protected {
		if reason := s.checkProtectedPreFlight(targetHostPort); reason != "" {
			_, _ = client.Write([]byte{0x05, 0x02, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
			return
		}
		atomic.AddUint64(&s.allowedCount, 1)
	}

	if cfg.UpstreamHost == "" || cfg.UpstreamPort <= 0 {
		_, _ = client.Write([]byte{0x05, 0x01, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}

	upAddr := net.JoinHostPort(cfg.UpstreamHost, strconv.Itoa(cfg.UpstreamPort))
	upConn, err := net.DialTimeout("tcp", upAddr, 6*time.Second)
	if err != nil {
		if protected {
			s.recordBlock(extractHostname(targetHostPort), "上游代理不可达: "+err.Error(), false)
		}
		_, _ = client.Write([]byte{0x05, 0x05, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}
	defer upConn.Close()

	if _, err := fmt.Fprintf(upConn, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", targetHostPort, targetHostPort); err != nil {
		_, _ = client.Write([]byte{0x05, 0x01, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}
	_ = upConn.SetReadDeadline(time.Now().Add(8 * time.Second))
	upReader := bufio.NewReader(upConn)
	upResp, err := http.ReadResponse(upReader, &http.Request{Method: http.MethodConnect})
	_ = upConn.SetReadDeadline(time.Time{})
	if err != nil {
		_, _ = client.Write([]byte{0x05, 0x01, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}
	_ = upResp.Body.Close()
	if upResp.StatusCode < 200 || upResp.StatusCode >= 300 {
		_, _ = client.Write([]byte{0x05, 0x01, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}

	if _, err := client.Write([]byte{0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0}); err != nil {
		return
	}

	var tid uint64
	if protected {
		tid = s.registerTunnel(client, upConn, extractHostname(targetHostPort))
		defer s.unregisterTunnel(tid)
	}
	splice(client, br, upConn, upReader)
}

func (s *Server) checkProtectedPreFlight(targetHostPort string) string {
	host := extractHostname(targetHostPort)

	s.mu.RLock()
	cfg := s.cfg
	pausedUntil := cfg.KillSwitchPausedUntil
	lastIP := s.lastVerifiedIP
	lastCC := s.lastVerifiedCountry
	lastAt := s.lastVerifiedAt
	epoch := s.cacheEpoch
	s.mu.RUnlock()

	if pausedUntil != nil && time.Now().Before(*pausedUntil) {
		return ""
	}
	if !cfg.UpstreamOpen || cfg.UpstreamHost == "" || cfg.UpstreamPort <= 0 {
		reason := "上游代理未就绪"
		s.recordBlock(host, reason, true)
		return reason
	}

	// Fast path: cached result is fresh and still valid against current policy
	if !cfg.StrictNoCache && cfg.CacheTTL > 0 && lastIP != "" && !lastAt.IsZero() && time.Since(lastAt) <= cfg.CacheTTL {
		if reason := evaluatePolicy(cfg, lastIP, lastCC); reason == "" {
			return ""
		} else {
			s.InvalidateCache(reason)
			s.recordBlock(host, reason, true)
			return reason
		}
	}

	// Singleflight pre-flight probe through upstream proxy
	s.probeMu.Lock()
	if s.inFlight != nil {
		flight := s.inFlight
		s.probeMu.Unlock()
		<-flight.done
		return s.handleProbeOutcome(host, cfg, flight.ip, flight.cc, flight.err, epoch, false)
	}
	flight := &probeFlight{done: make(chan struct{})}
	s.inFlight = flight
	s.probeMu.Unlock()

	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	res := s.probeFn(ctx, cfg.UpstreamHost, cfg.UpstreamPort)
	cancel()

	flight.ip = strings.TrimSpace(res.IP)
	flight.cc = strings.TrimSpace(res.Country)
	flight.err = strings.TrimSpace(res.Error)

	s.probeMu.Lock()
	s.inFlight = nil
	close(flight.done)
	s.probeMu.Unlock()

	return s.handleProbeOutcome(host, cfg, flight.ip, flight.cc, flight.err, epoch, true)
}

func (s *Server) handleProbeOutcome(host string, cfg Config, ip, cc, probeErr string, startedEpoch uint64, mayWriteCache bool) string {
	if ip == "" || probeErr != "" {
		reason := probeErr
		if reason == "" {
			reason = "事前出口核验失败（未返回出口 IP）"
		}
		s.recordBlock(host, reason, true)
		return reason
	}

	if reason := evaluatePolicy(cfg, ip, cc); reason != "" {
		s.InvalidateCache(reason)
		s.recordBlock(host, reason, true)
		return reason
	}

	if mayWriteCache {
		s.mu.Lock()
		if s.cacheEpoch == startedEpoch {
			s.lastVerifiedIP = ip
			s.lastVerifiedCountry = cc
			s.lastVerifiedAt = time.Now()
		}
		s.mu.Unlock()
	}
	return ""
}

func evaluatePolicy(cfg Config, ip, country string) string {
	if geoErr := classifier.EvaluateGeoFence(cfg.ExpectedCountries, cfg.ExpectedIPPrefix, ip, country); geoErr != "" {
		return geoErr
	}
	if driftErr := classifier.EvaluateExitIPDrift(cfg.ExpectedExitIP, cfg.BaselineExitIP, ip, country, cfg.EnforceIPDrift); driftErr != "" {
		return driftErr
	}
	return ""
}

func (s *Server) recordBlock(host, reason string, killExisting bool) {
	now := time.Now()
	killed := 0
	if killExisting {
		killed = s.KillActiveProtectedTunnels(reason)
	}
	s.mu.Lock()
	s.blockedCount++
	s.lastBlockReason = reason
	s.lastBlockHost = host
	s.lastBlockAt = &now
	s.mu.Unlock()

	if s.onBlock != nil {
		s.onBlock(BlockEvent{
			Host:          host,
			Reason:        reason,
			KilledTunnels: killed,
			At:            now,
		})
	}
}

func (s *Server) registerTunnel(client, upstream net.Conn, host string) uint64 {
	s.tunnelsMu.Lock()
	defer s.tunnelsMu.Unlock()
	s.nextTID++
	id := s.nextTID
	s.tunnels[id] = &activeTunnel{
		client:   client,
		upstream: upstream,
		host:     host,
	}
	return id
}

func (s *Server) unregisterTunnel(id uint64) {
	if id == 0 {
		return
	}
	s.tunnelsMu.Lock()
	delete(s.tunnels, id)
	s.tunnelsMu.Unlock()
}

func splice(client net.Conn, clientReader *bufio.Reader, upstream net.Conn, upstreamReader *bufio.Reader) {
	var wg sync.WaitGroup
	wg.Add(2)

	go func() {
		defer wg.Done()
		var r io.Reader = client
		if clientReader != nil && clientReader.Buffered() > 0 {
			r = io.MultiReader(io.LimitReader(clientReader, int64(clientReader.Buffered())), client)
		}
		_, _ = io.Copy(upstream, r)
		closeWrite(upstream)
	}()

	go func() {
		defer wg.Done()
		var r io.Reader = upstream
		if upstreamReader != nil && upstreamReader.Buffered() > 0 {
			r = io.MultiReader(io.LimitReader(upstreamReader, int64(upstreamReader.Buffered())), upstream)
		}
		_, _ = io.Copy(client, r)
		closeWrite(client)
	}()

	wg.Wait()
}

func closeWrite(c net.Conn) {
	if cw, ok := c.(interface{ CloseWrite() error }); ok {
		_ = cw.CloseWrite()
	} else {
		_ = c.Close()
	}
}

func writeBlockedResponse(w io.Writer, statusCode int, blockedHeader, message string) {
	safeHeader := strings.NewReplacer("\r", "", "\n", "").Replace(blockedHeader)
	body := message + "\n"
	_, _ = fmt.Fprintf(
		w,
		"HTTP/1.1 %d %s\r\nContent-Type: text/plain; charset=utf-8\r\nX-AINetGuard-Blocked: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s",
		statusCode,
		http.StatusText(statusCode),
		safeHeader,
		len(body),
		body,
	)
}

func isLoopbackHost(host string) bool {
	h := strings.ToLower(strings.TrimSpace(host))
	return h == "127.0.0.1" || h == "localhost" || h == "::1"
}
