package updater

import (
	"fmt"
	"strings"
)

func escapePS(s string) string {
	return strings.ReplaceAll(s, "'", "''")
}

func buildNSISUpdateScript(pid int, setupPath, currentExe, logPath, scriptPath string) string {
	return fmt.Sprintf(`$ErrorActionPreference = 'Stop'
$logPath = '%s'
$scriptPath = '%s'
function Write-Log([string]$msg) {
  $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'
  Add-Content -Path $logPath -Value "[$ts] $msg" -Encoding UTF8 -ErrorAction SilentlyContinue
}
try {
  Write-Log "=== AI NetGuard NSIS Updater Started (wait PID=%d) ==="
  $pidToWait = %d
  for ($i = 0; $i -lt 20; $i++) {
    if (-not (Get-Process -Id $pidToWait -ErrorAction SilentlyContinue)) {
      Write-Log "Target process PID=$pidToWait exited after $($i * 200)ms."
      break
    }
    Start-Sleep -Milliseconds 200
  }
  if (Get-Process -Id $pidToWait -ErrorAction SilentlyContinue) {
    Write-Log "Target process PID=$pidToWait still alive after 4s; forcing Stop-Process."
    Stop-Process -Id $pidToWait -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
  }
  $setup = '%s'
  Unblock-File -Path $setup -ErrorAction SilentlyContinue
  Write-Log "Running silent installer: $setup /S"
  $proc = Start-Process -FilePath $setup -ArgumentList '/S' -Wait -PassThru -WindowStyle Hidden
  Write-Log "Installer finished with ExitCode=$($proc.ExitCode)"
  if ($proc.ExitCode -ne 0) {
    throw "Installer exited with code $($proc.ExitCode)"
  }
  Remove-Item -Force -ErrorAction SilentlyContinue $setup
  $target = Join-Path $env:LOCALAPPDATA 'Programs\AI NetGuard\AI-NetGuard.exe'
  if (-not (Test-Path $target)) { $target = '%s' }
  Start-Sleep -Milliseconds 300
  if (Test-Path $target) {
    $workDir = Split-Path -Parent $target
    Write-Log "Relaunching upgraded app: $target"
    Start-Process -FilePath $target -WorkingDirectory $workDir
  } else {
    Write-Log "ERROR: Upgraded executable not found at $target"
  }
} catch {
  Write-Log "ERROR: $($_.Exception.Message)"
  throw
} finally {
  Remove-Item -Force -ErrorAction SilentlyContinue $scriptPath
}
`, escapePS(logPath), escapePS(scriptPath), pid, pid, escapePS(setupPath), escapePS(currentExe))
}

func buildPortableUpdateScript(pid int, stageDir, appDir, zipPath, currentExe, logPath, scriptPath string) string {
	return fmt.Sprintf(`$ErrorActionPreference = 'Stop'
$logPath = '%s'
$scriptPath = '%s'
function Write-Log([string]$msg) {
  $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'
  Add-Content -Path $logPath -Value "[$ts] $msg" -Encoding UTF8 -ErrorAction SilentlyContinue
}
function Copy-WithRetry([string]$src, [string]$dst) {
  for ($attempt = 1; $attempt -le 5; $attempt++) {
    try {
      Copy-Item -Force -Path $src -Destination $dst
      return
    } catch {
      if ($attempt -eq 5) { throw }
      Start-Sleep -Milliseconds 300
    }
  }
}
try {
  Write-Log "=== AI NetGuard Portable Updater Started (wait PID=%d) ==="
  $pidToWait = %d
  for ($i = 0; $i -lt 20; $i++) {
    if (-not (Get-Process -Id $pidToWait -ErrorAction SilentlyContinue)) {
      Write-Log "Target process PID=$pidToWait exited after $($i * 200)ms."
      break
    }
    Start-Sleep -Milliseconds 200
  }
  if (Get-Process -Id $pidToWait -ErrorAction SilentlyContinue) {
    Write-Log "Target process PID=$pidToWait still alive after 4s; forcing Stop-Process."
    Stop-Process -Id $pidToWait -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
  }
  $stage = '%s'
  $dest = '%s'
  $zipPath = '%s'
  $newMain = Get-ChildItem -Path $stage -Filter 'AI-NetGuard.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($newMain) {
    $dstMain = Join-Path $dest 'AI-NetGuard.exe'
    Write-Log "Updating AI-NetGuard.exe -> $dstMain"
    Copy-WithRetry $newMain.FullName $dstMain
  }
  $newCLI = Get-ChildItem -Path $stage -Filter 'ai-netguard.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($newCLI) {
    $cliDir = Join-Path $dest 'cli'
    if (-not (Test-Path $cliDir)) { New-Item -ItemType Directory -Force -Path $cliDir | Out-Null }
    $dstCLI = Join-Path $cliDir 'ai-netguard.exe'
    Write-Log "Updating ai-netguard.exe -> $dstCLI"
    Copy-WithRetry $newCLI.FullName $dstCLI
  }
  Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $stage
  Remove-Item -Force -ErrorAction SilentlyContinue $zipPath
  $mainExe = Join-Path $dest 'AI-NetGuard.exe'
  if (-not (Test-Path $mainExe)) { $mainExe = '%s' }
  Start-Sleep -Milliseconds 300
  if (Test-Path $mainExe) {
    Write-Log "Relaunching portable app: $mainExe"
    Start-Process -FilePath $mainExe -WorkingDirectory $dest
  } else {
    Write-Log "ERROR: Portable executable not found at $mainExe"
  }
} catch {
  Write-Log "ERROR: $($_.Exception.Message)"
  throw
} finally {
  Remove-Item -Force -ErrorAction SilentlyContinue $scriptPath
}
`, escapePS(logPath), escapePS(scriptPath), pid, pid, escapePS(stageDir), escapePS(appDir), escapePS(zipPath), escapePS(currentExe))
}
