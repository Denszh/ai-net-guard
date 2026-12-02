//go:build !windows

package updater

import "fmt"

func IsInstalledLayout() bool {
	return false
}

func applyUpdate(_, _ string) error {
	return fmt.Errorf("applyUpdate 仅在 Windows 上可用")
}
