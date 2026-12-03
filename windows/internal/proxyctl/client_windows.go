//go:build windows

package proxyctl

import (
	"bufio"
	"bytes"
	"io"
	"net/http"
	"strings"
	"sync"
	"syscall"
	"time"
)

var (
	modKernel32Pipe = syscall.NewLazyDLL("kernel32.dll")
	procCancelIoEx  = modKernel32Pipe.NewProc("CancelIoEx")
)

type winPipe struct {
	mu     sync.Mutex
	handle syscall.Handle
	closed bool
}

func openNamedPipe(pipePath string) (*winPipe, error) {
	p16, err := syscall.UTF16PtrFromString(pipePath)
	if err != nil {
		return nil, err
	}
	h, err := syscall.CreateFile(
		p16,
		syscall.GENERIC_READ|syscall.GENERIC_WRITE,
		0,
		nil,
		syscall.OPEN_EXISTING,
		0,
		0,
	)
	if err != nil {
		return nil, err
	}
	return &winPipe{handle: h}, nil
}

func (p *winPipe) Read(b []byte) (int, error) {
	var n uint32
	err := syscall.ReadFile(p.handle, b, &n, nil)
	if err != nil {
		// ERROR_BROKEN_PIPE (109) marks clean EOF after Connection: close.
		if errno, ok := err.(syscall.Errno); ok && errno == 109 {
			return int(n), io.EOF
		}
		return int(n), err
	}
	return int(n), nil
}

func (p *winPipe) Write(b []byte) (int, error) {
	var n uint32
	err := syscall.WriteFile(p.handle, b, &n, nil)
	if err != nil {
		return int(n), err
	}
	return int(n), nil
}

func (p *winPipe) cancelIO() {
	p.mu.Lock()
	h := p.handle
	closed := p.closed
	p.mu.Unlock()
	if !closed && h != 0 {
		_, _, _ = procCancelIoEx.Call(uintptr(h), 0)
	}
}

func (p *winPipe) Close() error {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return nil
	}
	p.closed = true
	return syscall.CloseHandle(p.handle)
}

// pipeRoundTripper executes strict sequential Write -> ReadResponse over a synchronous
// Win32 named pipe handle so WriteFile and ReadFile never execute concurrently on the handle.
type pipeRoundTripper struct {
	pipePath string
	timeout  time.Duration
}

func (rt *pipeRoundTripper) RoundTrip(req *http.Request) (*http.Response, error) {
	p, err := openNamedPipe(rt.pipePath)
	if err != nil {
		return nil, err
	}
	timer := time.AfterFunc(rt.timeout, func() {
		p.cancelIO()
	})
	defer timer.Stop()
	defer p.Close()

	reqCopy := req.Clone(req.Context())
	reqCopy.Close = true
	if reqCopy.Host == "" {
		reqCopy.Host = "localhost"
	}
	if err := reqCopy.Write(p); err != nil {
		return nil, err
	}

	resp, err := http.ReadResponse(bufio.NewReaderSize(p, 32*1024), reqCopy)
	if err != nil {
		return nil, err
	}
	bodyBytes, err := io.ReadAll(io.LimitReader(resp.Body, 4*1024*1024))
	_ = resp.Body.Close()
	if err != nil {
		return nil, err
	}
	resp.Body = io.NopCloser(bytes.NewReader(bodyBytes))
	resp.ContentLength = int64(len(bodyBytes))
	return resp, nil
}

func discoverWindowsTargets() []controllerTarget {
	cfgPipe, cfgTCP, secret := readClashVergeHints()

	var targets []controllerTarget
	seenPipe := map[string]bool{}
	addPipe := func(pipePath, label string) {
		p := strings.TrimSpace(pipePath)
		if p == "" {
			return
		}
		low := strings.ToLower(p)
		if seenPipe[low] {
			return
		}
		seenPipe[low] = true
		targets = append(targets, controllerTarget{
			source:  label,
			secret:  secret,
			baseURL: "http://localhost",
			newClient: func(timeout time.Duration) *http.Client {
				return &http.Client{
					Transport: &pipeRoundTripper{
						pipePath: p,
						timeout:  timeout,
					},
				}
			},
		})
	}

	if cfgPipe != "" {
		addPipe(cfgPipe, "Clash Verge 管道 ("+cfgPipe+")")
	}
	addPipe(`\\.\pipe\verge-mihomo`, `Clash Verge (\\.\pipe\verge-mihomo)`)
	addPipe(`\\.\pipe\mihomo`, `Mihomo (\\.\pipe\mihomo)`)

	seenTCP := map[string]bool{}
	addTCP := func(addr string) {
		a := strings.TrimSpace(strings.TrimPrefix(strings.TrimPrefix(addr, "http://"), "https://"))
		if a == "" {
			return
		}
		if strings.HasPrefix(a, ":") {
			a = "127.0.0.1" + a
		} else if strings.HasPrefix(a, "0.0.0.0:") {
			a = "127.0.0.1:" + strings.TrimPrefix(a, "0.0.0.0:")
		}
		if seenTCP[a] {
			return
		}
		seenTCP[a] = true
		targets = append(targets, controllerTarget{
			source:  "Clash/Mihomo Controller (" + a + ")",
			secret:  secret,
			baseURL: "http://" + a,
			newClient: func(timeout time.Duration) *http.Client {
				return &http.Client{
					Timeout: timeout,
					Transport: &http.Transport{
						Proxy:             nil,
						DisableKeepAlives: true,
					},
				}
			},
		})
	}

	if cfgTCP != "" {
		addTCP(cfgTCP)
	}
	for _, addr := range []string{"127.0.0.1:9097", "127.0.0.1:9090", "127.0.0.1:9099"} {
		addTCP(addr)
	}
	return targets
}

func ListGroups() ControllerSnapshot {
	return listGroupsFromTargets(discoverWindowsTargets())
}

func SwitchGroupNode(group, node string) error {
	return switchNodeFromTargets(discoverWindowsTargets(), group, node)
}
