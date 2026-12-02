//go:build windows

package updater

import (
	"archive/zip"
	"encoding/base64"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"unicode/utf16"
)

const (
	detachedProcess        = 0x00000008
	createNewProcessGroup  = 0x00000200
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

	if installKind == "nsis" {
		script := fmt.Sprintf(`
$pidToWait = %d
for ($i = 0; $i -lt 40; $i++) {
  if (-not (Get-Process -Id $pidToWait -ErrorAction SilentlyContinue)) { break }
  Start-Sleep -Milliseconds 150
}
Start-Process -FilePath '%s' -ArgumentList '/S' -Wait
Remove-Item -Force -ErrorAction SilentlyContinue '%s'
$target = Join-Path $env:LOCALAPPDATA 'Programs\AI NetGuard\AI-NetGuard.exe'
if (-not (Test-Path $target)) { $target = '%s' }
if (Test-Path $target) { Start-Process -FilePath $target }
`, pid, escapePS(downloadedPath), escapePS(downloadedPath), escapePS(exe))
		return startDetachedPowerShell(script)
	}

	stageDir := filepath.Join(filepath.Dir(downloadedPath), "stage")
	_ = os.RemoveAll(stageDir)
	if err := extractZip(downloadedPath, stageDir); err != nil {
		return fmt.Errorf("解压便携升级包失败: %w", err)
	}

	script := fmt.Sprintf(`
$pidToWait = %d
for ($i = 0; $i -lt 40; $i++) {
  if (-not (Get-Process -Id $pidToWait -ErrorAction SilentlyContinue)) { break }
  Start-Sleep -Milliseconds 150
}
$stage = '%s'
$dest = '%s'
$newMain = Get-ChildItem -Path $stage -Filter 'AI-NetGuard.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
if ($newMain) {
  Copy-Item -Force $newMain.FullName (Join-Path $dest 'AI-NetGuard.exe')
}
$newCLI = Get-ChildItem -Path $stage -Filter 'ai-netguard.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
if ($newCLI) {
  $cliDir = Join-Path $dest 'cli'
  if (-not (Test-Path $cliDir)) { New-Item -ItemType Directory -Force -Path $cliDir | Out-Null }
  Copy-Item -Force $newCLI.FullName (Join-Path $cliDir 'ai-netguard.exe')
}
Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $stage
Remove-Item -Force -ErrorAction SilentlyContinue '%s'
$mainExe = Join-Path $dest 'AI-NetGuard.exe'
if (-not (Test-Path $mainExe)) { $mainExe = '%s' }
if (Test-Path $mainExe) { Start-Process -FilePath $mainExe }
`, pid, escapePS(stageDir), escapePS(appDir), escapePS(downloadedPath), escapePS(exe))
	return startDetachedPowerShell(script)
}

func startDetachedPowerShell(script string) error {
	encoded := encodeUTF16LEBase64(script)
	cmd := exec.Command("powershell.exe", "-NoProfile", "-WindowStyle", "Hidden", "-ExecutionPolicy", "Bypass", "-EncodedCommand", encoded)
	cmd.SysProcAttr = &syscall.SysProcAttr{
		CreationFlags: detachedProcess | createNewProcessGroup,
		HideWindow:    true,
	}
	return cmd.Start()
}

func encodeUTF16LEBase64(s string) string {
	u := utf16.Encode([]rune(s))
	b := make([]byte, len(u)*2)
	for i, v := range u {
		b[i*2] = byte(v)
		b[i*2+1] = byte(v >> 8)
	}
	return base64.StdEncoding.EncodeToString(b)
}

func escapePS(s string) string {
	return strings.ReplaceAll(s, "'", "''")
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
