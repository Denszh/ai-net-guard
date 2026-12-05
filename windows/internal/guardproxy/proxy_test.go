package guardproxy

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"sync/atomic"
	"testing"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

// startMockUpstream creates a local HTTP CONNECT proxy that echoes payload bytes
// and counts how many CONNECT requests reached it.
func startMockUpstream(t *testing.T) (host string, port int, connectCount *atomic.Int64, cleanup func()) {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen mock upstream: %v", err)
	}
	var count atomic.Int64
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go func(conn net.Conn) {
				defer conn.Close()
				br := bufio.NewReader(conn)
				req, err := http.ReadRequest(br)
				if err != nil {
					return
				}
				if req.Method == http.MethodConnect {
					count.Add(1)
					_, _ = io.WriteString(conn, "HTTP/1.1 200 Connection Established\r\n\r\n")
					_, _ = io.Copy(conn, br)
				}
			}(c)
		}
	}()
	tcpAddr := ln.Addr().(*net.TCPAddr)
	return "127.0.0.1", tcpAddr.Port, &count, func() { _ = ln.Close() }
}

func dialConnect(t *testing.T, proxyAddr, target string, extraHeader string) (net.Conn, *http.Response, *bufio.Reader) {
	t.Helper()
	c, err := net.DialTimeout("tcp", proxyAddr, 2*time.Second)
	if err != nil {
		t.Fatalf("dial guard proxy %s: %v", proxyAddr, err)
	}
	_ = c.SetDeadline(time.Now().Add(3 * time.Second))
	reqStr := fmt.Sprintf("CONNECT %s HTTP/1.1\r\nHost: %s\r\n%s\r\n", target, target, extraHeader)
	if _, err := io.WriteString(c, reqStr); err != nil {
		_ = c.Close()
		t.Fatalf("write CONNECT: %v", err)
	}
	br := bufio.NewReader(c)
	resp, err := http.ReadResponse(br, &http.Request{Method: http.MethodConnect})
	if err != nil {
		_ = c.Close()
		t.Fatalf("read CONNECT response: %v", err)
	}
	_ = c.SetDeadline(time.Time{})
	return c, resp, br
}

func TestIsProtectedHost(t *testing.T) {
	cases := []struct {
		host string
		want bool
	}{
		{"api.anthropic.com:443", true},
		{"claude.ai:443", true},
		{"a-api.claude.ai:443", true},
		{"claudeusercontent.com:443", true},
		{"example.com:443", false},
		{"google.com:443", false},
	}
	for _, tc := range cases {
		if got := IsProtectedHost(tc.host); got != tc.want {
			t.Fatalf("IsProtectedHost(%q) = %v, want %v", tc.host, got, tc.want)
		}
	}
}

func TestGuardProxyAllowAndCacheHit(t *testing.T) {
	upHost, upPort, upConnects, cleanup := startMockUpstream(t)
	defer cleanup()

	var probeCalls atomic.Int64
	srv := New(func(_ context.Context, _ string, _ int) models.ExitProbeResult {
		probeCalls.Add(1)
		return models.ExitProbeResult{IP: "203.0.113.42", Country: "JP", CheckedAt: time.Now()}
	}, nil)
	if err := srv.Start(0); err != nil {
		t.Fatalf("start guard proxy: %v", err)
	}
	defer srv.Stop()

	srv.UpdateConfig(Config{
		UpstreamHost:      upHost,
		UpstreamPort:      upPort,
		UpstreamOpen:      true,
		ExpectedCountries: "JP",
		ExpectedExitIP:    "203.0.113.42",
		BaselineExitIP:    "203.0.113.42",
		EnforceIPDrift:    true,
		CacheTTL:          5 * time.Second,
	})

	addr := srv.Status().ListenAddr
	c1, resp1, br1 := dialConnect(t, addr, "api.anthropic.com:443", "")
	if resp1.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 on matching IP, got %d", resp1.StatusCode)
	}
	_ = resp1.Body.Close()
	_, _ = io.WriteString(c1, "hello")
	buf := make([]byte, 5)
	if _, err := io.ReadFull(br1, buf); err != nil || string(buf) != "hello" {
		t.Fatalf("echo failed: %v (%q)", err, string(buf))
	}
	_ = c1.Close()

	// Second request within cache TTL should hit cache without running another probe
	c2, resp2, _ := dialConnect(t, addr, "claude.ai:443", "")
	if resp2.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 on cached hit, got %d", resp2.StatusCode)
	}
	_ = resp2.Body.Close()
	_ = c2.Close()

	if probeCalls.Load() != 1 {
		t.Fatalf("expected exactly 1 probe call (cache hit on 2nd), got %d", probeCalls.Load())
	}
	if upConnects.Load() != 2 {
		t.Fatalf("expected 2 upstream CONNECT calls, got %d", upConnects.Load())
	}
	if st := srv.Status(); st.AllowedCount != 2 || st.BlockedCount != 0 {
		t.Fatalf("unexpected counters: %+v", st)
	}
}

func TestGuardProxyBlocksIPDriftWithZeroUpstreamBytes(t *testing.T) {
	upHost, upPort, upConnects, cleanup := startMockUpstream(t)
	defer cleanup()

	var currentIP atomic.Value
	currentIP.Store("203.0.113.42")

	var blockCalled atomic.Int64
	srv := New(func(_ context.Context, _ string, _ int) models.ExitProbeResult {
		return models.ExitProbeResult{IP: currentIP.Load().(string), Country: "JP", CheckedAt: time.Now()}
	}, func(_ BlockEvent) {
		blockCalled.Add(1)
	})
	if err := srv.Start(0); err != nil {
		t.Fatalf("start: %v", err)
	}
	defer srv.Stop()

	srv.UpdateConfig(Config{
		UpstreamHost:      upHost,
		UpstreamPort:      upPort,
		UpstreamOpen:      true,
		ExpectedCountries: "JP",
		ExpectedExitIP:    "203.0.113.42",
		BaselineExitIP:    "203.0.113.42",
		EnforceIPDrift:    true,
		CacheTTL:          5 * time.Second,
	})

	addr := srv.Status().ListenAddr

	// Establish an active long-lived protected tunnel first (baseline IP matches)
	activeConn, respOK, _ := dialConnect(t, addr, "api.anthropic.com:443", "")
	if respOK.StatusCode != http.StatusOK {
		t.Fatalf("expected initial 200, got %d", respOK.StatusCode)
	}
	_ = respOK.Body.Close()
	defer activeConn.Close()

	// Now simulate IP drift + cache invalidation (e.g. proxy switched node)
	currentIP.Store("203.0.113.99")
	srv.InvalidateCache("node switched")

	beforeUpConnects := upConnects.Load()
	blockedConn, respBlocked, _ := dialConnect(t, addr, "api.anthropic.com:443", "")
	defer blockedConn.Close()

	if respBlocked.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("expected 503 on drifted IP, got %d", respBlocked.StatusCode)
	}
	if respBlocked.Header.Get("X-AINetGuard-Blocked") == "" {
		t.Fatalf("expected X-AINetGuard-Blocked header on 503")
	}
	_ = respBlocked.Body.Close()

	// Critical invariant: 0 upstream connections initiated for the drifted request!
	if upConnects.Load() != beforeUpConnects {
		t.Fatalf("drifted request leaked to upstream! before=%d after=%d", beforeUpConnects, upConnects.Load())
	}

	// Previously active protected tunnel should have been severed cleanly
	_ = activeConn.SetReadDeadline(time.Now().Add(500 * time.Millisecond))
	one := make([]byte, 1)
	if _, err := activeConn.Read(one); err == nil {
		t.Fatalf("expected pre-existing protected tunnel to be severed after drift")
	}

	// Non-protected domain still passes through untouched
	otherConn, respOther, _ := dialConnect(t, addr, "example.com:443", "")
	if respOther.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 for non-protected domain, got %d", respOther.StatusCode)
	}
	_ = respOther.Body.Close()
	_ = otherConn.Close()

	if blockCalled.Load() < 1 {
		t.Fatalf("expected onBlock callback to fire")
	}
	if st := srv.Status(); st.BlockedCount == 0 || st.KilledTunnelsCount == 0 {
		t.Fatalf("expected blocked and killed tunnel counts > 0, got %+v", st)
	}
}

func TestGuardProxyRunDrill(t *testing.T) {
	upHost, upPort, upConnects, cleanup := startMockUpstream(t)
	defer cleanup()

	srv := New(func(_ context.Context, _ string, _ int) models.ExitProbeResult {
		return models.ExitProbeResult{IP: "203.0.113.42", Country: "JP", CheckedAt: time.Now()}
	}, nil)
	if err := srv.Start(0); err != nil {
		t.Fatalf("start: %v", err)
	}
	defer srv.Stop()

	srv.UpdateConfig(Config{
		UpstreamHost: upHost,
		UpstreamPort: upPort,
		UpstreamOpen: true,
		CacheTTL:     3 * time.Second,
	})

	drill := srv.RunDrill()
	if !drill.Passed || drill.StatusCode != http.StatusServiceUnavailable || drill.UpstreamBytesSent != 0 {
		t.Fatalf("expected passing 503 0-byte drill, got %+v", drill)
	}
	if upConnects.Load() != 0 {
		t.Fatalf("expected 0 upstream connects during drill, got %d", upConnects.Load())
	}
}

func TestGuardProxyStrictNoCacheCatchesImmediateIPRotationAndProbeFailure(t *testing.T) {
	upHost, upPort, upConnects, cleanup := startMockUpstream(t)
	defer cleanup()

	var currentIP atomic.Value
	currentIP.Store("203.0.113.42")
	var probeCalls atomic.Int64

	srv := New(func(_ context.Context, _ string, _ int) models.ExitProbeResult {
		probeCalls.Add(1)
		ip := currentIP.Load().(string)
		if ip == "" {
			return models.ExitProbeResult{Error: "probe timeout", CheckedAt: time.Now()}
		}
		return models.ExitProbeResult{IP: ip, Country: "JP", CheckedAt: time.Now()}
	}, nil)
	if err := srv.Start(0); err != nil {
		t.Fatalf("start: %v", err)
	}
	defer srv.Stop()

	srv.UpdateConfig(Config{
		UpstreamHost:      upHost,
		UpstreamPort:      upPort,
		UpstreamOpen:      true,
		ExpectedCountries: "JP",
		ExpectedExitIP:    "203.0.113.42",
		BaselineExitIP:    "203.0.113.42",
		EnforceIPDrift:    true,
		CacheTTL:          10 * time.Second,
		StrictNoCache:     true,
	})
	if st := srv.Status(); !st.StrictNoCache || st.CacheTTLSeconds != 0 {
		t.Fatalf("expected strict no-cache status, got %+v", st)
	}

	addr := srv.Status().ListenAddr

	activeConn, resp1, _ := dialConnect(t, addr, "claude.ai:443", "")
	if resp1.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 on matching IP, got %d", resp1.StatusCode)
	}
	_ = resp1.Body.Close()
	defer activeConn.Close()

	// Rotate upstream exit IP silently WITHOUT calling InvalidateCache: 2nd request must still probe and block!
	currentIP.Store("203.0.113.88")
	upBefore := upConnects.Load()
	c2, resp2, _ := dialConnect(t, addr, "api.anthropic.com:443", "")
	defer c2.Close()
	if resp2.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("expected 503 on silent IP rotation under strict mode, got %d", resp2.StatusCode)
	}
	_ = resp2.Body.Close()
	if upConnects.Load() != upBefore {
		t.Fatalf("strict mode leaked drifted request upstream")
	}

	// Pre-existing tunnel should be severed cleanly
	_ = activeConn.SetReadDeadline(time.Now().Add(500 * time.Millisecond))
	one := make([]byte, 1)
	if _, err := activeConn.Read(one); err == nil {
		t.Fatalf("expected pre-existing protected tunnel to be severed under strict mode")
	}

	// Empty / failed probe must also fail closed (503)
	currentIP.Store("")
	c3, resp3, _ := dialConnect(t, addr, "claude.ai:443", "")
	defer c3.Close()
	if resp3.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("expected 503 when probe fails in strict mode, got %d", resp3.StatusCode)
	}
	_ = resp3.Body.Close()

	if probeCalls.Load() != 3 {
		t.Fatalf("expected 3 live probes (0 cache hits), got %d", probeCalls.Load())
	}
}

func TestGuardProxySocks5MixedAllowAndDriftBlock(t *testing.T) {
	upHost, upPort, upConnects, cleanup := startMockUpstream(t)
	defer cleanup()

	var currentIP atomic.Value
	currentIP.Store("203.0.113.42")

	srv := New(func(_ context.Context, _ string, _ int) models.ExitProbeResult {
		return models.ExitProbeResult{IP: currentIP.Load().(string), Country: "JP", CheckedAt: time.Now()}
	}, nil)
	if err := srv.Start(0); err != nil {
		t.Fatalf("start: %v", err)
	}
	defer srv.Stop()

	srv.UpdateConfig(Config{
		UpstreamHost:      upHost,
		UpstreamPort:      upPort,
		UpstreamOpen:      true,
		ExpectedCountries: "JP",
		ExpectedExitIP:    "203.0.113.42",
		BaselineExitIP:    "203.0.113.42",
		EnforceIPDrift:    true,
		StrictNoCache:     true,
	})
	addr := srv.Status().ListenAddr

	socksDial := func(domain string) (byte, net.Conn) {
		c, err := net.DialTimeout("tcp", addr, 2*time.Second)
		if err != nil {
			t.Fatalf("dial gate: %v", err)
		}
		_ = c.SetDeadline(time.Now().Add(3 * time.Second))
		if _, err := c.Write([]byte{0x05, 0x01, 0x00}); err != nil {
			t.Fatalf("greeting: %v", err)
		}
		greetResp := make([]byte, 2)
		if _, err := io.ReadFull(c, greetResp); err != nil || greetResp[0] != 0x05 || greetResp[1] != 0x00 {
			t.Fatalf("bad socks5 greeting resp: %v %x", err, greetResp)
		}
		req := []byte{0x05, 0x01, 0x00, 0x03, byte(len(domain))}
		req = append(req, []byte(domain)...)
		req = append(req, 0x01, 0xBB) // 443
		if _, err := c.Write(req); err != nil {
			t.Fatalf("write req: %v", err)
		}
		rep := make([]byte, 10)
		if _, err := io.ReadFull(c, rep); err != nil {
			t.Fatalf("read rep: %v", err)
		}
		return rep[1], c
	}

	rep1, c1 := socksDial("api.anthropic.com")
	if rep1 != 0x00 {
		t.Fatalf("expected socks5 success 0x00, got 0x%02x", rep1)
	}
	_, _ = c1.Write([]byte("ping-socks5"))
	echo := make([]byte, 11)
	if _, err := io.ReadFull(c1, echo); err != nil || string(echo) != "ping-socks5" {
		t.Fatalf("socks5 echo mismatch: %q %v", string(echo), err)
	}
	_ = c1.Close()

	// Rotate IP -> SOCKS5 must block with 0x02 and 0 upstream bytes
	currentIP.Store("203.0.113.99")
	upBefore := upConnects.Load()
	rep2, c2 := socksDial("claude.ai")
	_ = c2.Close()
	if rep2 != 0x02 {
		t.Fatalf("expected socks5 block 0x02 on IP drift, got 0x%02x", rep2)
	}
	if upConnects.Load() != upBefore {
		t.Fatalf("socks5 drifted request leaked upstream")
	}
}
