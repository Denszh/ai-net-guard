//go:build !windows

package platform

import "context"

type TrayCallbacks struct {
	DashboardURL     func() string
	OnOpenDashboard  func()
	TooltipText      func() string
	KillSwitchActive func() bool
	IsPaused         func() bool
	OnToggleKS       func()
	OnTogglePause    func()
	OnRunAudit       func()
	OnCheckUpdate    func()
	OnPowerResume    func()
	OnExit           func()
}

type TrayController struct{}

func StartTray(_ context.Context, _ TrayCallbacks) *TrayController {
	return &TrayController{}
}

func (t *TrayController) UpdateTooltip(_ string) {}
func (t *TrayController) ShowBalloon(_, _ string, _ bool) {}
func (t *TrayController) Close() {}
