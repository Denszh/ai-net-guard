Unicode true
!include "MUI2.nsh"

!ifndef VERSION
  !define VERSION "1.3.11"
!endif

Name "AI NetGuard"
OutFile "..\dist\AINetGuard-v${VERSION}-windows-amd64-setup.exe"
InstallDir "$LOCALAPPDATA\Programs\AI NetGuard"
InstallDirRegKey HKCU "Software\AINetGuard" "InstallDir"
RequestExecutionLevel user
ShowInstDetails show
ShowUnInstDetails show

!define MUI_ICON "..\winres\app.ico"
!define MUI_UNICON "..\winres\app.ico"
!define MUI_ABORTWARNING
!define MUI_FINISHPAGE_RUN "$INSTDIR\AI-NetGuard.exe"
!define MUI_FINISHPAGE_RUN_TEXT "立即启动 AI NetGuard"

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES

!insertmacro MUI_LANGUAGE "SimpChinese"
!insertmacro MUI_LANGUAGE "English"

Section "AI NetGuard (主程序 + 命令行工具)" SecMain
  SectionIn RO

  ; 安装前关闭正在运行的旧实例，防止文件占用
  nsExec::ExecToStack 'taskkill /F /IM AI-NetGuard.exe'
  Pop $0
  Pop $1
  Sleep 300

  SetOutPath "$INSTDIR"
  File "..\dist\AI-NetGuard.exe"
  File "..\README.md"

  SetOutPath "$INSTDIR\cli"
  File /oname=ai-netguard.exe "..\dist\cli\ai-netguard.exe"

  SetOutPath "$INSTDIR"
  WriteUninstaller "$INSTDIR\Uninstall.exe"

  ; 创建桌面与开始菜单快捷方式
  CreateShortCut "$DESKTOP\AI NetGuard.lnk" "$INSTDIR\AI-NetGuard.exe" "" "$INSTDIR\AI-NetGuard.exe" 0
  CreateDirectory "$SMPROGRAMS\AI NetGuard"
  CreateShortCut "$SMPROGRAMS\AI NetGuard\AI NetGuard.lnk" "$INSTDIR\AI-NetGuard.exe" "" "$INSTDIR\AI-NetGuard.exe" 0
  CreateShortCut "$SMPROGRAMS\AI NetGuard\卸载 AI NetGuard.lnk" "$INSTDIR\Uninstall.exe" "" "$INSTDIR\Uninstall.exe" 0

  ; 写入安装目录与卸载信息（添加/删除程序）
  WriteRegStr HKCU "Software\AINetGuard" "InstallDir" "$INSTDIR"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\AINetGuard" "DisplayName" "AI NetGuard"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\AINetGuard" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\AINetGuard" "DisplayIcon" "$INSTDIR\AI-NetGuard.exe"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\AINetGuard" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\AINetGuard" "Publisher" "AI NetGuard"
  WriteRegDWORD HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\AINetGuard" "NoModify" 1
  WriteRegDWORD HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\AINetGuard" "NoRepair" 1

  ; 将 CLI 目录幂等加入当前用户 PATH
  nsExec::ExecToStack 'powershell -NoProfile -ExecutionPolicy Bypass -Command "$$d = \"$INSTDIR\cli\"; $$cur = [Environment]::GetEnvironmentVariable(\"Path\", \"User\"); if (-not $$cur) { $$cur = \"\" }; $$parts = $$cur.Split(\";\", [System.StringSplitOptions]::RemoveEmptyEntries); if ($$parts -notcontains $$d) { [Environment]::SetEnvironmentVariable(\"Path\", (($$parts + $$d) -join \";\"), \"User\") }"'
  Pop $0
  Pop $1

  ; 检查 Edge WebView2 Runtime（Win11 和大部分 Win10 已预装），缺失则静默在线补装
  ReadRegStr $0 HKLM "SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}" "pv"
  StrCmp $0 "" 0 webview2_ok
  ReadRegStr $0 HKCU "Software\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}" "pv"
  StrCmp $0 "" 0 webview2_ok
  DetailPrint "正在安装 Microsoft Edge WebView2 Runtime..."
  nsExec::ExecToStack 'powershell -NoProfile -ExecutionPolicy Bypass -Command "try { $$tmp = Join-Path $$env:TEMP \"MicrosoftEdgeWebview2Setup.exe\"; Invoke-WebRequest -UseBasicParsing -Uri \"https://go.microsoft.com/fwlink/p/?LinkId=2124703\" -OutFile $$tmp; Start-Process -FilePath $$tmp -ArgumentList \"/silent /install\" -Wait; Remove-Item -Force -ErrorAction SilentlyContinue $$tmp } catch {}"'
  Pop $0
  Pop $1
webview2_ok:
SectionEnd

Section "Uninstall"
  nsExec::ExecToStack 'taskkill /F /IM AI-NetGuard.exe'
  Pop $0
  Pop $1
  Sleep 300

  Delete "$DESKTOP\AI NetGuard.lnk"
  Delete "$SMPROGRAMS\AI NetGuard\AI NetGuard.lnk"
  Delete "$SMPROGRAMS\AI NetGuard\卸载 AI NetGuard.lnk"
  RMDir "$SMPROGRAMS\AI NetGuard"

  Delete "$INSTDIR\AI-NetGuard.exe"
  Delete "$INSTDIR\README.md"
  Delete "$INSTDIR\Uninstall.exe"
  Delete "$INSTDIR\cli\ai-netguard.exe"
  RMDir "$INSTDIR\cli"
  RMDir "$INSTDIR"

  ; 从用户 PATH 移除 CLI 目录并清理开机启动项
  nsExec::ExecToStack 'powershell -NoProfile -ExecutionPolicy Bypass -Command "$$d = \"$INSTDIR\cli\"; $$cur = [Environment]::GetEnvironmentVariable(\"Path\", \"User\"); if ($$cur) { $$next = ($$cur.Split(\";\", [System.StringSplitOptions]::RemoveEmptyEntries) | Where-Object { $$_ -ne $$d }) -join \";\"; [Environment]::SetEnvironmentVariable(\"Path\", $$next, \"User\") }"'
  Pop $0
  Pop $1

  DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "AINetGuard"
  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\AINetGuard"
  DeleteRegKey HKCU "Software\AINetGuard"
SectionEnd
