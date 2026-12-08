$ErrorActionPreference = 'Stop'

$Repo = 'Denszh/ai-net-guard'
$Version = if ($env:VERSION) { $env:VERSION } else { 'latest' }
$UsePortable = ($env:PORTABLE -eq '1')
$NoLaunch = ($env:NO_LAUNCH -eq '1')
$NoCLI = ($env:NO_CLI -eq '1')

$Arch = switch ($env:PROCESSOR_ARCHITECTURE) {
    'ARM64' { 'arm64' }
    default { 'amd64' }
}
if ($env:PROCESSOR_ARCHITEW6432 -eq 'ARM64') {
    $Arch = 'arm64'
}

if ($Version -eq 'latest') {
    $ApiUrl = "https://api.github.com/repos/$Repo/releases/latest"
} else {
    $Tag = if ($Version.StartsWith('v')) { $Version } else { "v$Version" }
    $ApiUrl = "https://api.github.com/repos/$Repo/releases/tags/$Tag"
}

Write-Host "==> Querying GitHub Release ($Version) for Windows ($Arch)..." -ForegroundColor Cyan
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$Headers = @{
    'Accept'     = 'application/vnd.github+json'
    'User-Agent' = 'AINetGuard-Installer'
}
$Release = Invoke-RestMethod -Uri $ApiUrl -Headers $Headers
$TagName = $Release.tag_name

$Asset = $null
if (-not $UsePortable -and $Arch -eq 'amd64') {
    $Asset = $Release.assets | Where-Object { $_.name -like '*windows-amd64-setup.exe' } | Select-Object -First 1
}
if (-not $Asset) {
    $Asset = $Release.assets | Where-Object { $_.name -like "*windows-$Arch-portable.zip" } | Select-Object -First 1
}
if (-not $Asset) {
    $Asset = $Release.assets | Where-Object { $_.name -like '*windows-amd64-portable.zip' } | Select-Object -First 1
}
if (-not $Asset) {
    throw "No matching Windows release asset found in $TagName."
}

$TempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("ainetguard-install-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $TempDir | Out-Null

try {
    $OutFile = Join-Path $TempDir $Asset.name
    Write-Host "==> Downloading $($Asset.name) ($TagName)..." -ForegroundColor Cyan
    Invoke-WebRequest -Uri $Asset.browser_download_url -OutFile $OutFile -UseBasicParsing

    if ($Asset.digest -and $Asset.digest.StartsWith('sha256:')) {
        $ExpectedSha = $Asset.digest.Substring(7).ToLowerInvariant()
        $ActualSha = (Get-FileHash -Path $OutFile -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($ActualSha -ne $ExpectedSha) {
            throw "SHA-256 verification failed! Expected $ExpectedSha, got $ActualSha"
        }
        Write-Host "==> SHA-256 verified ($($ActualSha.Substring(0, 16))...)" -ForegroundColor Green
    }

    if ($Asset.name.EndsWith('-setup.exe')) {
        Write-Host "==> Launching installer..." -ForegroundColor Cyan
        $Proc = Start-Process -FilePath $OutFile -Wait -PassThru
        if ($Proc.ExitCode -ne 0) {
            throw "Installer exited with code $($Proc.ExitCode)"
        }
        Write-Host "`n✓ AI NetGuard $TagName installed!" -ForegroundColor Green
    } else {
        $InstallRoot = Join-Path $env:LOCALAPPDATA 'AINetGuard'
        if (Test-Path $InstallRoot) {
            Get-Process -Name 'AI-NetGuard','ai-netguard' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 300
        }
        New-Item -ItemType Directory -Force -Path $InstallRoot | Out-Null
        Write-Host "==> Extracting portable package to $InstallRoot..." -ForegroundColor Cyan
        Expand-Archive -Path $OutFile -DestinationPath $InstallRoot -Force

        $CliExe = Join-Path $InstallRoot 'cli\ai-netguard.exe'
        if (-not (Test-Path $CliExe)) {
            $CliExe = Get-ChildItem -Path $InstallRoot -Filter 'ai-netguard.exe' -Recurse | Select-Object -ExpandProperty FullName -First 1
        }
        if (-not $NoCLI -and $CliExe -and (Test-Path $CliExe)) {
            Write-Host "==> Registering ai-netguard CLI in PATH..." -ForegroundColor Cyan
            & $CliExe install-cli
        }

        $GuiExe = Join-Path $InstallRoot 'AI-NetGuard.exe'
        if (-not (Test-Path $GuiExe)) {
            $GuiExe = Get-ChildItem -Path $InstallRoot -Filter 'AI-NetGuard.exe' -Recurse | Select-Object -ExpandProperty FullName -First 1
        }
        if (-not $NoLaunch -and $GuiExe -and (Test-Path $GuiExe)) {
            Write-Host "==> Launching AI NetGuard..." -ForegroundColor Cyan
            Start-Process -FilePath $GuiExe
        }
        Write-Host "`n✓ AI NetGuard $TagName installed to $InstallRoot" -ForegroundColor Green
    }
    Write-Host "  Repo: https://github.com/$Repo"
} finally {
    Remove-Item -Path $TempDir -Recurse -Force -ErrorAction SilentlyContinue
}
