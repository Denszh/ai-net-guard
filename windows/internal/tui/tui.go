package tui

import (
	"bufio"
	"fmt"
	"os"
	"strings"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/audit"
	"github.com/Denszh/ai-net-guard/windows/internal/cli"
	"github.com/Denszh/ai-net-guard/windows/internal/config"
	"github.com/Denszh/ai-net-guard/windows/internal/models"
	"github.com/Denszh/ai-net-guard/windows/internal/platform"
	"github.com/Denszh/ai-net-guard/windows/internal/rules"
)

type Tab int

const (
	TabOverview Tab = iota
	TabAudit
	TabRules
	TabDryRun
)

func Run(initialTab Tab, args []string) int {
	platform.EnableVirtualTerminal()
	style := cli.AutoStyle(args)

	if !cli.IsStdinTTY() {
		// Non-interactive fallback: print status and exit
		fmt.Println(cli.StatusOutput(false, true, style))
		return 0
	}

	tab := initialTab
	cmdCh := make(chan byte, 16)
	go func() {
		reader := bufio.NewReader(os.Stdin)
		for {
			line, err := reader.ReadString('\n')
			if err != nil {
				return
			}
			line = strings.TrimSpace(strings.ToLower(line))
			if line == "" {
				cmdCh <- 'r'
				continue
			}
			cmdCh <- line[0]
		}
	}()

	render := func(t Tab) {
		fmt.Print("\x1b[2J\x1b[H")
		printBanner(t, style)
		switch t {
		case TabOverview:
			fmt.Println(cli.StatusOutput(false, true, style))
		case TabAudit:
			out, _ := cli.AuditOutput(false, true, style)
			fmt.Println(out)
		case TabRules:
			svcs := map[models.RuleServiceGroup]bool{
				models.ServiceClaude: true,
				models.ServiceOpenAI: true,
				models.ServiceCursor: true,
				models.ServiceGemini: true,
			}
			content := rules.Generate(models.RuleClash, svcs, "PROXY", nil)
			fmt.Println(cli.RenderCard("Clash / FlClash / Mihomo 防风控规则", style.Brand("YAML"), strings.Split(content, "\n")[:18], style.CardWidth, cli.ToneBrand, style))
		case TabDryRun:
			res := cli.DryRunOutput(false, style)
			fmt.Println(res.Output)
		}
		fmt.Printf("\n  %s  [1]概览  [2]体检  [3]规则  [4]演练  [r]刷新  [f]一键修复  [q]退出 > ",
			style.Dim("输入数字/字母后按回车:"))
	}

	render(tab)
	ticker := time.NewTicker(8 * time.Second)
	defer ticker.Stop()

	for {
		select {
		case ch := <-cmdCh:
			switch ch {
			case 'q':
				fmt.Println("\n已退出 AI NetGuard TUI。")
				return 0
			case '1':
				tab = TabOverview
			case '2':
				tab = TabAudit
			case '3':
				tab = TabRules
			case '4':
				tab = TabDryRun
			case 'f':
				res := cli.RunFixCommand([]string{"all"}, style)
				fmt.Println("\n" + res.Output)
				time.Sleep(1500 * time.Millisecond)
			case 'r':
				// refresh
			}
			render(tab)
		case <-ticker.C:
			render(tab)
		}
	}
}

func printBanner(active Tab, style cli.TerminalStyle) {
	tabs := []struct {
		t     Tab
		label string
	}{
		{TabOverview, "1·实时概览"},
		{TabAudit, "2·7项体检"},
		{TabRules, "3·防漏规则"},
		{TabDryRun, "4·沙盒演练"},
	}
	var parts []string
	for _, item := range tabs {
		if item.t == active {
			parts = append(parts, style.BoldBrand("["+item.label+"]"))
		} else {
			parts = append(parts, style.Dim(" "+item.label+" "))
		}
	}
	s := config.Load()
	_ = audit.RunAudit
	ks := style.Amber("KillSwitch:关")
	if s.KillSwitchEnabled {
		ks = style.Green("KillSwitch:开")
	}
	fmt.Printf("  %s  %s   %s\n\n", style.Bold("AI NetGuard Windows"), strings.Join(parts, " "), ks)
}
