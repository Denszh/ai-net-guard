package main

import (
	"context"
	"fmt"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/cli"
	"github.com/Denszh/ai-net-guard/windows/internal/config"
	"github.com/Denszh/ai-net-guard/windows/internal/engine"
	"github.com/Denszh/ai-net-guard/windows/internal/mcp"
	"github.com/Denszh/ai-net-guard/windows/internal/models"
	"github.com/Denszh/ai-net-guard/windows/internal/platform"
	"github.com/Denszh/ai-net-guard/windows/internal/tui"
	"github.com/Denszh/ai-net-guard/windows/internal/updater"
	"github.com/Denszh/ai-net-guard/windows/internal/web"

	"github.com/Denszh/ai-net-guard/windows/internal/i18n"
)

func main() {
	os.Exit(run(os.Args))
}

func run(args []string) int {
	if len(args) >= 2 {
		cmd := args[1]
		switch cmd {
		case "--sleep-helper":
			sec := 20
			if len(args) >= 3 {
				if v, err := strconv.Atoi(args[2]); err == nil && v > 0 {
					sec = v
				}
			}
			time.Sleep(time.Duration(sec) * time.Second)
			return 0

		case "mcp":
			if len(args) == 2 {
				mcp.RunStdioLoop()
				return 0
			}
			return cli.Run(args)

		case "tui", "watch":
			tab := tui.TabOverview
			switch strings.ToLower(cli.ValueAfter("--tab", args[2:])) {
			case "audit":
				tab = tui.TabAudit
			case "rules":
				tab = tui.TabRules
			case "dry-run", "dryrun":
				tab = tui.TabDryRun
			}
			return tui.Run(tab, args)

		case "ui", "tray", "daemon":
			return runDaemon(args[2:], cmd == "daemon")
		}
		return cli.Run(args)
	}

	// Default behavior with no args:
	// If invoked as `ai-netguard` CLI without args and attached to a TTY, or as tray GUI:
	// Start Tray + Web Dashboard (if invoked as *-tray* or double-clicked on Windows).
	exeBase := strings.ToLower(filepath.Base(args[0]))
	if strings.Contains(exeBase, "tray") || !cli.IsStdinTTY() {
		return runDaemon(nil, false)
	}
	return runDaemon(nil, false)
}

func runDaemon(subArgs []string, headless bool) int {
	platform.EnableVirtualTerminal()
	i18n.SetOverride(config.LoadUILanguage())
	port := 17899
	if pStr := cli.ValueAfter("--port", subArgs); pStr != "" {
		if p, err := strconv.Atoi(pStr); err == nil && p > 0 {
			port = p
		}
	}
	noBrowser := headless || cli.HasFlag("--no-browser", subArgs)
	browserMode := cli.HasFlag("--browser", subArgs)
	startMinimized := cli.HasFlag("--minimized", subArgs)
	noTray := cli.HasFlag("--no-tray", subArgs)

	if !headless {
		releaseLock, alreadyRunning := platform.AcquireSingleInstance()
		if alreadyRunning {
			if !startMinimized {
				hc := &http.Client{Timeout: 1500 * time.Millisecond}
				resp, err := hc.Post(fmt.Sprintf("http://127.0.0.1:%d/api/show-window", port), "application/json", http.NoBody)
				if err == nil {
					_ = resp.Body.Close()
				}
			}
			return 0
		}
		defer releaseLock()
	}

	eng := engine.NewMonitorEngine()
	srv, err := web.Start(eng, port)
	if err != nil {
		fmt.Fprintf(os.Stderr, "启动本地控制台失败: %v\n", err)
		return 1
	}
	defer srv.Close()

	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	eng.SetOnRequestQuit(cancel)

	var desktopWin atomic.Pointer[platform.DesktopWindow]
	showOrOpenUI := func() {
		if w := desktopWin.Load(); w != nil {
			w.Show()
			return
		}
		if browserMode {
			platform.OpenBrowser(srv.URL())
		} else {
			platform.OpenAppWindowOrBrowser(srv.URL())
		}
	}
	srv.SetOnShowWindow(showOrOpenUI)

	var trayCtrl *platform.TrayController
	if !noTray {
		trayCtrl = platform.StartTray(ctx, platform.TrayCallbacks{
			DashboardURL:    srv.URL,
			OnOpenDashboard: showOrOpenUI,
			TooltipText: func() string {
				st := eng.State()
				ks := "保护关"
				if st.KillSwitchEffectivelyOn {
					ks = "保护开"
				}
				if st.ClaudeProbe != nil && st.ClaudeProbe.IP != "" {
					return fmt.Sprintf("AI NetGuard · %s %s · %s", st.ClaudeProbe.Country, st.ClaudeProbe.IP, ks)
				}
				return "AI NetGuard · " + ks
			},
			KillSwitchActive: func() bool {
				return eng.State().KillSwitchEffectivelyOn
			},
			IsPaused: func() bool {
				return eng.State().KillSwitchPauseRemainSec > 0
			},
			OnToggleKS: func() {
				cur := eng.State().Settings.KillSwitchEnabled
				eng.SetKillSwitchEnabled(!cur)
			},
			OnTogglePause: func() {
				if eng.State().KillSwitchPauseRemainSec > 0 {
					eng.ResumeKillSwitchFromPause()
				} else {
					eng.PauseKillSwitch(15)
				}
			},
			OnRunAudit: func() {
				eng.RunHealthAudit()
			},
			OnCheckUpdate: func() {
				showOrOpenUI()
				eng.CheckForUpdates(true)
			},
			OnPowerResume: func() {
				eng.TriggerWakeOrNetworkGuard("系统唤醒")
			},
			OnExit: func() {
				cancel()
			},
		})

		eng.OnLeakAlert = func(alert models.LeakAlert) {
			if eng.State().Settings.EnableLeakNotifications && alert.Severity != "info" {
				trayCtrl.ShowBalloon("AI NetGuard 安全告警", alert.Message, true)
			}
		}

		eng.OnUpdateAvailable = func(st updater.Status) {
			trayCtrl.ShowBalloon(
				"AI NetGuard 发现新版本 v"+st.LatestVersion,
				"点击托盘打开主窗口，可一键校验并自动升级到最新版。",
				false,
			)
		}

		// Periodically refresh tray tooltip
		go func() {
			t := time.NewTicker(4 * time.Second)
			defer t.Stop()
			for {
				select {
				case <-ctx.Done():
					return
				case <-t.C:
					st := eng.State()
					ks := i18n.Translate("断网保护:关")
					if st.KillSwitchPauseRemainSec > 0 {
						ks = i18n.Translate(fmt.Sprintf("暂停:%dm", (st.KillSwitchPauseRemainSec+59)/60))
					} else if st.KillSwitchEffectivelyOn {
						ks = i18n.Translate("断网保护:开")
					}
					exit := i18n.Translate("未探测")
					if st.ClaudeProbe != nil && st.ClaudeProbe.IP != "" {
						exit = fmt.Sprintf("%s %s", st.ClaudeProbe.Country, st.ClaudeProbe.IP)
					}
					trayCtrl.UpdateTooltip(fmt.Sprintf("AI NetGuard · %s · %s", exit, ks))
				}
			}
		}()
	}

	eng.Start()
	defer eng.Stop()

	fmt.Printf("%s", i18n.Translate(fmt.Sprintf("AI NetGuard v%s 已启动\n", models.AppVersion)))
	fmt.Printf("%s", i18n.Translate(fmt.Sprintf("本地控制台地址: %s\n", srv.URL())))

	if !noBrowser && !browserMode {
		go func() {
			<-ctx.Done()
			if w := desktopWin.Load(); w != nil {
				w.Quit()
			}
			time.AfterFunc(3*time.Second, func() {
				if trayCtrl != nil {
					trayCtrl.Close()
				}
				os.Exit(0)
			})
		}()
		if winErr := platform.RunDesktopWindow(srv.URL(), startMinimized, func(w *platform.DesktopWindow) {
			desktopWin.Store(w)
		}); winErr != nil {
			fmt.Fprintf(os.Stderr, "WebView2 窗口不可用，已回退到应用窗口模式: %v\n", winErr)
			if !startMinimized {
				platform.OpenAppWindowOrBrowser(srv.URL())
			}
			<-ctx.Done()
		} else {
			cancel()
		}
	} else {
		if !noBrowser && !startMinimized {
			showOrOpenUI()
		}
		<-ctx.Done()
	}

	if trayCtrl != nil {
		trayCtrl.Close()
	}
	return 0
}
