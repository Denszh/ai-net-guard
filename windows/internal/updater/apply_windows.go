//go:build windows

package updater

import (
	"archive/zip"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
)

const (
	createNewProcessGroup = 0x00000200
	createNoWindow        = 0x08000000
)

func IsInstalledLayout() bool {
	exe, err := os.Executable()
	if err != nil {
		return false
	}
	_, err = os.Stat(filepath.Join(filepath.Dir(exe), "Uninstall.exe"))
	return err == nil
}

func applyUpdate(downloadedPath, installKind string) error {
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	appDir := filepath.Dir(exe)
	pid := os.Getpid()
	updateDir := filepath.Dir(downloadedPath)
	logPath := filepath.Join(updateDir, "updater.log")
	scriptPath := filepath.Join(updateDir, "apply-update.ps1")

	var script string
	if installKind == "nsis" {
		script = buildNSISUpdateScript(pid, downloadedPath, exe, logPath, scriptPath)
	} else {
		stageDir := filepath.Join(updateDir, "stage")
		_ = os.RemoveAll(stageDir)
		if err := extractZip(downloadedPath, stageDir); err != nil {
			return fmt.Errorf("解压便携升级包失败: %w", err)
		}
		script = buildPortableUpdateScript(pid, stageDir, appDir, downloadedPath, exe, logPath, scriptPath)
	}

	// Write UTF-8 with BOM so Windows PowerShell 5.1 parses Chinese paths cleanly.
	if err := os.WriteFile(scriptPath, []byte("\ufeff"+script), 0o600); err != nil {
		return fmt.Errorf("写入更新脚本失败: %w", err)
	}

	cmd := exec.Command("powershell.exe", "-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-ExecutionPolicy", "Bypass", "-File", scriptPath)
	cmd.SysProcAttr = &syscall.SysProcAttr{
		CreationFlags: createNoWindow | createNewProcessGroup,
		HideWindow:    true,
	}
	return cmd.Start()
}

func extractZip(zipPath, destDir string) error {
	r, err := zip.OpenReader(zipPath)
	if err != nil {
		return err
	}
	defer r.Close()

	if err := os.MkdirAll(destDir, 0o755); err != nil {
		return err
	}
	cleanDest := filepath.Clean(destDir) + string(os.PathSeparator)

	for _, f := range r.File {
		target := filepath.Clean(filepath.Join(destDir, f.Name))
		if !strings.HasPrefix(target, cleanDest) {
			return fmt.Errorf("非法压缩路径: %s", f.Name)
		}
		if f.FileInfo().IsDir() {
			if err := os.MkdirAll(target, 0o755); err != nil {
				return err
			}
			continue
		}
		if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
			return err
		}
		rc, err := f.Open()
		if err != nil {
			return err
		}
		out, err := os.OpenFile(target, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o755)
		if err != nil {
			_ = rc.Close()
			return err
		}
		_, copyErr := io.Copy(out, rc)
		_ = out.Close()
		_ = rc.Close()
		if copyErr != nil {
			return copyErr
		}
	}
	return nil
}
