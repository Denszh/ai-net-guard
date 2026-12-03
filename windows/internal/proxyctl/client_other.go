//go:build !windows

package proxyctl

import (
	"context"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"time"
)

func discoverUnixTargets() []controllerTarget {
	var targets []controllerTarget

	var sockets []string
	sockets = append(sockets, "/tmp/verge/verge-mihomo.sock", "/tmp/mihomo.sock")
	if home, err := os.UserHomeDir(); err == nil {
		sockets = append(sockets, filepath.Join(home, "Library", "Application Support", "io.github.clash-verge-rev.clash-verge-rev", "verge-mihomo.sock"))
	}

	for _, sock := range sockets {
		if _, err := os.Stat(sock); err != nil {
			continue
		}
		s := sock
		targets = append(targets, controllerTarget{
			source:  "Clash Verge Socket (" + s + ")",
			baseURL: "http://localhost",
			newClient: func(timeout time.Duration) *http.Client {
				return &http.Client{
					Timeout: timeout,
					Transport: &http.Transport{
						DisableKeepAlives: true,
						DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
							return (&net.Dialer{Timeout: timeout}).DialContext(ctx, "unix", s)
						},
					},
				}
			},
		})
	}

	for _, addr := range []string{"127.0.0.1:9097", "127.0.0.1:9090", "127.0.0.1:9099"} {
		a := addr
		targets = append(targets, controllerTarget{
			source:  "Clash/Mihomo Controller (" + a + ")",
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
	return targets
}

func ListGroups() ControllerSnapshot {
	return listGroupsFromTargets(discoverUnixTargets())
}

func SwitchGroupNode(group, node string) error {
	return switchNodeFromTargets(discoverUnixTargets(), group, node)
}
