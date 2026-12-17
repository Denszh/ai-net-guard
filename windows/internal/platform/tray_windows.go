//go:build windows

package platform

import (
	"context"
	"encoding/binary"
	"runtime"
	"sync"
	"syscall"
	"unsafe"

	"github.com/Denszh/ai-net-guard/windows/internal/i18n"
)

var (
	modUser32  = syscall.NewLazyDLL("user32.dll")
	modShell32 = syscall.NewLazyDLL("shell32.dll")

	procRegisterClassExW   = modUser32.NewProc("RegisterClassExW")
	procCreateWindowExW    = modUser32.NewProc("CreateWindowExW")
	procDefWindowProcW     = modUser32.NewProc("DefWindowProcW")
	procGetMessageW        = modUser32.NewProc("GetMessageW")
	procTranslateMessage   = modUser32.NewProc("TranslateMessage")
	procDispatchMessageW   = modUser32.NewProc("DispatchMessageW")
	procPostQuitMessage    = modUser32.NewProc("PostQuitMessage")
	procPostMessageW       = modUser32.NewProc("PostMessageW")
	procCreatePopupMenu    = modUser32.NewProc("CreatePopupMenu")
	procAppendMenuW        = modUser32.NewProc("AppendMenuW")
	procTrackPopupMenu     = modUser32.NewProc("TrackPopupMenu")
	procDestroyMenu        = modUser32.NewProc("DestroyMenu")
	procGetCursorPos       = modUser32.NewProc("GetCursorPos")
	procSetForegroundWin   = modUser32.NewProc("SetForegroundWindow")
	procCreateIconFromBits = modUser32.NewProc("CreateIconFromResourceEx")
	procDestroyIcon        = modUser32.NewProc("DestroyIcon")

	procShellNotifyIconW = modShell32.NewProc("Shell_NotifyIconW")
	procGetModuleHandleW = modKernel32.NewProc("GetModuleHandleW")
)

const (
	wmAppTray       = 0x8000 + 1
	wmDestroy       = 0x0002
	wmCommand       = 0x0111
	wmLButtonDblClk = 0x0203
	wmRButtonUp     = 0x0205
	wmLButtonUp     = 0x0202
	wmPowerBroad    = 0x0218

	pbtApmResumeAuto    = 0x0012
	pbtApmResumeSuspend = 0x0007

	nimAdd    = 0x00000000
	nimModify = 0x00000001
	nimDelete = 0x00000002

	nifMessage = 0x00000001
	nifIcon    = 0x00000002
	nifTip     = 0x00000004
	nifInfo    = 0x00000010

	niifWarning = 0x00000002
	niifInfo    = 0x00000001

	mfString    = 0x00000000
	mfSeparator = 0x00000800
	mfChecked   = 0x00000008

	tpmRightAlign  = 0x0008
	tpmBottomAlign = 0x0020
	tpmReturnCmd   = 0x0100

	menuOpenDashboard = 1001
	menuToggleKS      = 1002
	menuPauseResume   = 1003
	menuRunAudit      = 1004
	menuToggleStartup = 1005
	menuExit          = 1006
	menuOpenBrowser   = 1007
	menuCheckUpdate   = 1008
)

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

type TrayController struct {
	cb     TrayCallbacks
	mu     sync.Mutex
	hwnd   uintptr
	hIcon  uintptr
	closed bool
}

type wndClassExW struct {
	CbSize        uint32
	Style         uint32
	LpfnWndProc   uintptr
	CbClsExtra    int32
	CbWndExtra    int32
	HInstance     uintptr
	HIcon         uintptr
	HCursor       uintptr
	HbrBackground uintptr
	LpszMenuName  *uint16
	LpszClassName *uint16
	HIconSm       uintptr
}

type notifyIconDataW struct {
	CbSize           uint32
	HWnd             uintptr
	UID              uint32
	UFlags           uint32
	UCallbackMessage uint32
	HIcon            uintptr
	SzTip            [128]uint16
	DwState          uint32
	DwStateMask      uint32
	SzInfo           [256]uint16
	UVersion         uint32
	SzInfoTitle      [64]uint16
	DwInfoFlags      uint32
	GuidItem         [16]byte
	HBalloonIcon     uintptr
}

type point struct {
	X int32
	Y int32
}

type msgStruct struct {
	HWnd    uintptr
	Message uint32
	WParam  uintptr
	LParam  uintptr
	Time    uint32
	Pt      point
}

var (
	activeTrayMu sync.Mutex
	activeTray   *TrayController
)

func StartTray(ctx context.Context, cb TrayCallbacks) *TrayController {
	tc := &TrayController{cb: cb}
	activeTrayMu.Lock()
	activeTray = tc
	activeTrayMu.Unlock()

	ready := make(chan struct{})
	go func() {
		tc.runLoop(ready)
	}()
	<-ready

	go func() {
		<-ctx.Done()
		tc.Close()
	}()
	return tc
}

func (t *TrayController) runLoop(ready chan struct{}) {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()

	hInst, _, _ := procGetModuleHandleW.Call(0)
	clsName, _ := syscall.UTF16PtrFromString("AINetGuardTrayWindow")

	wndProc := syscall.NewCallback(func(hwnd uintptr, msg uint32, wParam, lParam uintptr) uintptr {
		switch msg {
		case wmAppTray:
			switch uint32(lParam) {
			case wmLButtonDblClk, wmLButtonUp:
				if t.cb.OnOpenDashboard != nil {
					t.cb.OnOpenDashboard()
				} else if t.cb.DashboardURL != nil {
					OpenBrowser(t.cb.DashboardURL())
				}
			case wmRButtonUp:
				t.showMenu(hwnd)
			}
			return 0
		case wmPowerBroad:
			if wParam == pbtApmResumeAuto || wParam == pbtApmResumeSuspend {
				if t.cb.OnPowerResume != nil {
					go t.cb.OnPowerResume()
				}
			}
			return 1
		case wmDestroy:
			procPostQuitMessage.Call(0)
			return 0
		}
		ret, _, _ := procDefWindowProcW.Call(hwnd, uintptr(msg), wParam, lParam)
		return ret
	})

	wc := wndClassExW{
		CbSize:        uint32(unsafe.Sizeof(wndClassExW{})),
		LpfnWndProc:   wndProc,
		HInstance:     hInst,
		LpszClassName: clsName,
	}
	_, _, _ = procRegisterClassExW.Call(uintptr(unsafe.Pointer(&wc)))

	title, _ := syscall.UTF16PtrFromString("AI NetGuard")
	hwnd, _, _ := procCreateWindowExW.Call(
		0,
		uintptr(unsafe.Pointer(clsName)),
		uintptr(unsafe.Pointer(title)),
		0, 0, 0, 0, 0,
		0, 0, hInst, 0,
	)

	hIcon := buildShieldGlobeIcon()
	t.mu.Lock()
	t.hwnd = hwnd
	t.hIcon = hIcon
	t.mu.Unlock()

	if hwnd != 0 {
		nid := notifyIconDataW{
			CbSize:           uint32(unsafe.Sizeof(notifyIconDataW{})),
			HWnd:             hwnd,
			UID:              1,
			UFlags:           nifMessage | nifIcon | nifTip,
			UCallbackMessage: wmAppTray,
			HIcon:            hIcon,
		}
		copyUTF16(nid.SzTip[:], i18n.Translate("AI NetGuard · AI 客户端出站护盾"))
		_, _, _ = procShellNotifyIconW.Call(nimAdd, uintptr(unsafe.Pointer(&nid)))
	}

	close(ready)
	if hwnd == 0 {
		return
	}

	var m msgStruct
	for {
		r, _, _ := procGetMessageW.Call(uintptr(unsafe.Pointer(&m)), 0, 0, 0)
		if int32(r) <= 0 {
			break
		}
		procTranslateMessage.Call(uintptr(unsafe.Pointer(&m)))
		procDispatchMessageW.Call(uintptr(unsafe.Pointer(&m)))
	}

	t.removeIcon()
}

func (t *TrayController) showMenu(hwnd uintptr) {
	menu, _, _ := procCreatePopupMenu.Call()
	if menu == 0 {
		return
	}
	defer procDestroyMenu.Call(menu)

	appendItem := func(flags uintptr, id uintptr, label string) {
		if label == "" {
			procAppendMenuW.Call(menu, flags, id, 0)
			return
		}
		u16, _ := syscall.UTF16PtrFromString(label)
		procAppendMenuW.Call(menu, flags, id, uintptr(unsafe.Pointer(u16)))
	}

	ksOn := t.cb.KillSwitchActive != nil && t.cb.KillSwitchActive()
	paused := t.cb.IsPaused != nil && t.cb.IsPaused()
	autostart := IsLaunchAtLoginEnabled()

	appendItem(mfString, menuOpenDashboard, i18n.Translate("打开 AI NetGuard 主窗口"))
	appendItem(mfString, menuOpenBrowser, i18n.Translate("在浏览器中打开 (127.0.0.1)"))
	appendItem(mfSeparator, 0, "")
	ksFlag := uintptr(mfString)
	if ksOn {
		ksFlag |= mfChecked
	}
	appendItem(ksFlag, menuToggleKS, i18n.Translate("断网防漏保护 (Kill Switch)"))
	if paused {
		appendItem(mfString, menuPauseResume, i18n.Translate("立即恢复断网保护"))
	} else {
		appendItem(mfString, menuPauseResume, i18n.Translate("临时暂停保护 (15 分钟)"))
	}
	appendItem(mfString, menuRunAudit, i18n.Translate("立即运行 7 项安全体检"))
	appendItem(mfString, menuCheckUpdate, i18n.Translate("检查软件更新"))
	appendItem(mfSeparator, 0, "")
	startFlag := uintptr(mfString)
	if autostart {
		startFlag |= mfChecked
	}
	appendItem(startFlag, menuToggleStartup, i18n.Translate("开机自动启动"))
	appendItem(mfSeparator, 0, "")
	appendItem(mfString, menuExit, i18n.Translate("退出 AI NetGuard"))

	var pt point
	procGetCursorPos.Call(uintptr(unsafe.Pointer(&pt)))
	procSetForegroundWin.Call(hwnd)
	cmd, _, _ := procTrackPopupMenu.Call(menu, tpmRightAlign|tpmBottomAlign|tpmReturnCmd, uintptr(pt.X), uintptr(pt.Y), 0, hwnd, 0)

	switch cmd {
	case menuOpenDashboard:
		if t.cb.OnOpenDashboard != nil {
			t.cb.OnOpenDashboard()
		} else if t.cb.DashboardURL != nil {
			OpenBrowser(t.cb.DashboardURL())
		}
	case menuOpenBrowser:
		if t.cb.DashboardURL != nil {
			OpenBrowser(t.cb.DashboardURL())
		}
	case menuToggleKS:
		if t.cb.OnToggleKS != nil {
			go t.cb.OnToggleKS()
		}
	case menuPauseResume:
		if t.cb.OnTogglePause != nil {
			go t.cb.OnTogglePause()
		}
	case menuRunAudit:
		if t.cb.OnRunAudit != nil {
			go t.cb.OnRunAudit()
		}
	case menuCheckUpdate:
		if t.cb.OnCheckUpdate != nil {
			go t.cb.OnCheckUpdate()
		}
	case menuToggleStartup:
		_ = SetLaunchAtLogin(!autostart)
	case menuExit:
		if t.cb.OnExit != nil {
			go t.cb.OnExit()
		}
		t.Close()
	}
}

func (t *TrayController) UpdateTooltip(tip string) {
	t.mu.Lock()
	hwnd := t.hwnd
	hIcon := t.hIcon
	closed := t.closed
	t.mu.Unlock()
	if closed || hwnd == 0 {
		return
	}
	nid := notifyIconDataW{
		CbSize: uint32(unsafe.Sizeof(notifyIconDataW{})),
		HWnd:   hwnd,
		UID:    1,
		UFlags: nifTip | nifIcon,
		HIcon:  hIcon,
	}
	copyUTF16(nid.SzTip[:], tip)
	_, _, _ = procShellNotifyIconW.Call(nimModify, uintptr(unsafe.Pointer(&nid)))
}

func (t *TrayController) ShowBalloon(title, body string, warning bool) {
	t.mu.Lock()
	hwnd := t.hwnd
	closed := t.closed
	t.mu.Unlock()
	if closed || hwnd == 0 {
		return
	}
	flags := uint32(niifInfo)
	if warning {
		flags = niifWarning
	}
	nid := notifyIconDataW{
		CbSize:      uint32(unsafe.Sizeof(notifyIconDataW{})),
		HWnd:        hwnd,
		UID:         1,
		UFlags:      nifInfo,
		DwInfoFlags: flags,
	}
	copyUTF16(nid.SzInfoTitle[:], i18n.Translate(title))
	copyUTF16(nid.SzInfo[:], i18n.Translate(body))
	_, _, _ = procShellNotifyIconW.Call(nimModify, uintptr(unsafe.Pointer(&nid)))
}

func (t *TrayController) removeIcon() {
	t.mu.Lock()
	hwnd := t.hwnd
	hIcon := t.hIcon
	t.hwnd = 0
	t.hIcon = 0
	t.mu.Unlock()
	if hwnd != 0 {
		nid := notifyIconDataW{
			CbSize: uint32(unsafe.Sizeof(notifyIconDataW{})),
			HWnd:   hwnd,
			UID:    1,
		}
		_, _, _ = procShellNotifyIconW.Call(nimDelete, uintptr(unsafe.Pointer(&nid)))
	}
	if hIcon != 0 {
		_, _, _ = procDestroyIcon.Call(hIcon)
	}
}

func (t *TrayController) Close() {
	t.mu.Lock()
	if t.closed {
		t.mu.Unlock()
		return
	}
	t.closed = true
	hwnd := t.hwnd
	t.mu.Unlock()
	if hwnd != 0 {
		procPostMessageW.Call(hwnd, wmDestroy, 0, 0)
	}
}

func copyUTF16(dst []uint16, s string) {
	u16, err := syscall.UTF16FromString(s)
	if err != nil {
		return
	}
	if len(u16) > len(dst) {
		copy(dst, u16[:len(dst)-1])
		dst[len(dst)-1] = 0
		return
	}
	copy(dst, u16)
}

// buildShieldGlobeIcon synthesizes a crisp 32x32 32-bit RGBA PNG-in-ICO/DIB HICON in memory
// so the tray app needs zero external .ico asset files.
func buildShieldGlobeIcon() uintptr {
	const w, h = 32, 32
	// BITMAPINFOHEADER (40 bytes) + XOR BGRA pixels (32*32*4) + AND mask (32*4)
	dibSize := 40 + w*h*4 + h*4
	buf := make([]byte, dibSize)

	binary.LittleEndian.PutUint32(buf[0:4], 40)           // biSize
	binary.LittleEndian.PutUint32(buf[4:8], w)            // biWidth
	binary.LittleEndian.PutUint32(buf[8:12], uint32(h*2)) // biHeight (XOR + AND)
	binary.LittleEndian.PutUint16(buf[12:14], 1)          // biPlanes
	binary.LittleEndian.PutUint16(buf[14:16], 32)         // biBitCount
	binary.LittleEndian.PutUint32(buf[16:20], 0)          // BI_RGB

	cx, cy := 15.5, 15.5
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			dx := float64(x) - cx
			dy := float64(y) - cy
			r2 := dx*dx + dy*dy
			var b, g, r, a uint8

			// Outer emerald/cyan shield ring + dark glass interior + globe meridians
			if r2 <= 14.2*14.2 && r2 >= 11.4*11.4 {
				// Ring gradient cyan -> emerald
				r, g, b, a = 45, 212, 191, 255
			} else if r2 < 11.4*11.4 {
				// Dark slate interior
				r, g, b, a = 15, 23, 42, 240
				// Latitude / longitude lines
				if absf(dy) < 0.85 || absf(dy-5.5) < 0.7 || absf(dy+5.5) < 0.7 ||
					absf(dx) < 0.85 || absf((dx*dx)/(6.2*6.2)+(dy*dy)/(11.0*11.0)-1.0) < 0.22 {
					r, g, b, a = 56, 189, 248, 255
				}
			}

			// DIB is bottom-up
			rowIdx := (h - 1 - y)
			off := 40 + (rowIdx*w+x)*4
			buf[off+0] = b
			buf[off+1] = g
			buf[off+2] = r
			buf[off+3] = a
		}
	}

	hIcon, _, _ := procCreateIconFromBits.Call(
		uintptr(unsafe.Pointer(&buf[0])),
		uintptr(len(buf)),
		1,          // fIcon = TRUE
		0x00030000, // dwVer
		w, h, 0,
	)
	return hIcon
}

func absf(v float64) float64 {
	if v < 0 {
		return -v
	}
	return v
}
