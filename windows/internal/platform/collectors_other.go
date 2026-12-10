//go:build !windows

package platform

import (
	"context"
	"fmt"
	"os/exec"
	"runtime"
	"strings"
	"syscall"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

func EnableVirtualTerminal() {}

func InvalidateNetworkCaches() {}

func CollectProcesses() map[int32]ProcessEntry {
	return map[int32]ProcessEntry{}
}

func CollectSockets(_ map[int32]bool) []RawSocket {
	return nil
}

func IdentifyListener(_ int) (string, string, bool) {
	return "", "", false
}

func ReadSystemProxy() SystemProxyInfo {
	return SystemProxyInfo{}
}

func CollectTunnels(_ *models.TunnelHealth) {}

func CollectInterfaceBytes() InterfaceBytes {
	return InterfaceBytes{}
}

func FreezeProcesses(pids []int32) []int32 {
	var out []int32
	for _, pid := range pids {
		if pid > 1 && syscall.Kill(int(pid), syscall.SIGSTOP) == nil {
			out = append(out, pid)
		}
	}
	return out
}

func ResumeProcesses(pids []int32) []int32 {
	var out []int32
	for _, pid := range pids {
		if pid > 1 && syscall.Kill(int(pid), syscall.SIGCONT) == nil {
			out = append(out, pid)
		}
	}
	return out
}

func TerminateProcesses(pids []int32) []int32 {
	var out []int32
	for _, pid := range pids {
		if pid > 1 && syscall.Kill(int(pid), syscall.SIGTERM) == nil {
			out = append(out, pid)
		}
	}
	return out
}

func IsProcessSuspended(_ int32) bool {
	return true
}

func CheckFirewall() FirewallInfo {
	return FirewallInfo{Known: false, Enabled: true, Detail: "非 Windows 环境（本地开发测试模式）"}
}

func ScanInstalledApplications() []models.InstalledAppInfo {
	return nil
}

func ResolveProxyAppPath(_ string) (string, bool) {
	return "", false
}

func DetectedAnyProxyApp() (string, string, bool) {
	return "", "", false
}

func IsLaunchAtLoginEnabled() bool {
	return false
}

func SetLaunchAtLogin(_ bool) error {
	return nil
}

func SafeLaunchApp(_ string, _ string, _ int) error {
	return fmt.Errorf("SafeLaunchApp 仅在 Windows 上可用")
}

func SafeLaunchAppWithScheme(_ string, _ string, _ string, _ int) error {
	return fmt.Errorf("SafeLaunchApp 仅在 Windows 上可用")
}

func OpenBrowser(url string) {
	if runtime.GOOS == "darwin" {
		_ = exec.Command("open", url).Start()
	}
}

func StarGitHubRepo(owner, repo string) bool {
	ghPath, err := exec.LookPath("gh")
	if err != nil || strings.TrimSpace(ghPath) == "" {
		return false
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, ghPath, "api", "-X", "PUT", fmt.Sprintf("/user/starred/%s/%s", owner, repo))
	return cmd.Run() == nil
}

func OpenAppWindowOrBrowser(url string) {
	OpenBrowser(url)
}

func OpenSystemProxySettings()    {}
func OpenSystemNetworkSettings()  {}
func OpenSystemDateTimeSettings() {}
func OpenFirewallSettings()      {}
func LaunchPath(_ string) error   { return nil }
