//go:build !windows

package platform

import "fmt"

type DesktopWindow struct{}

func AcquireSingleInstance() (release func(), alreadyRunning bool) {
	return func() {}, false
}

func RunDesktopWindow(_ string, _ bool, _ func(*DesktopWindow)) error {
	return fmt.Errorf("RunDesktopWindow 仅在 Windows 上可用")
}

func (d *DesktopWindow) Show() {}
func (d *DesktopWindow) Hide() {}
func (d *DesktopWindow) Quit() {}
