//go:build windows

package platform

import (
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"sync/atomic"
	"syscall"
	"unsafe"

	"github.com/jchv/go-webview2"

	"github.com/Denszh/ai-net-guard/windows/internal/i18n"
)

var (
	modDwmapi = syscall.NewLazyDLL("dwmapi.dll")

	procCreateMutexW          = modKernel32.NewProc("CreateMutexW")
	procWinCloseHandle        = modKernel32.NewProc("CloseHandle")
	procShowWindow            = modUser32.NewProc("ShowWindow")
	procSetWindowLongPtrW     = modUser32.NewProc("SetWindowLongPtrW")
	procCallWindowProcW       = modUser32.NewProc("CallWindowProcW")
	procGetWindowRect         = modUser32.NewProc("GetWindowRect")
	procSetWindowPos          = modUser32.NewProc("SetWindowPos")
	procDwmSetWindowAttribute = modDwmapi.NewProc("DwmSetWindowAttribute")
)

const (
	errorAlreadyExistsWin = 183

	swHide    = 0
	swShow    = 5
	swRestore = 9

	wmClose = 0x0010
	wmSize  = 0x0005

	sizeMinimized = 1

	swpNoMove     = 0x0002
	swpNoZOrder   = 0x0004
	swpNoActivate = 0x0010

	minWindowWidth  int32 = 900
	minWindowHeight int32 = 640

	dwmwaUseImmersiveDarkModeOld = 19
	dwmwaUseImmersiveDarkMode    = 20
)

type winRect struct {
	Left   int32
	Top    int32
	Right  int32
	Bottom int32
}

// DesktopWindow 封装 Windows 原生 WebView2 窗口，支持关闭时最小化到托盘与线程安全唤醒。
type DesktopWindow struct {
	wv        webview2.WebView
	hwnd      uintptr
	forceQuit atomic.Bool
}

// AcquireSingleInstance 确保桌面 GUI 仅运行一个实例。
func AcquireSingleInstance() (release func(), alreadyRunning bool) {
	namePtr, _ := syscall.UTF16PtrFromString("Local\\AINetGuardDesktopSingleton")
	handle, _, lastErr := procCreateMutexW.Call(0, 0, uintptr(unsafe.Pointer(namePtr)))
	if handle == 0 {
		return func() {}, false
	}
	if lastErr == syscall.Errno(errorAlreadyExistsWin) {
		_, _, _ = procWinCloseHandle.Call(handle)
		return func() {}, true
	}
	return func() {
		_, _, _ = procWinCloseHandle.Call(handle)
	}, false
}

// RunDesktopWindow 在调用协程（锁定 OS 线程）上启动原生 WebView2 桌面窗口并阻塞到退出。
func RunDesktopWindow(url string, startMinimized bool, onReady func(*DesktopWindow)) error {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()

	dataPath := webView2DataDir()
	_ = os.MkdirAll(dataPath, 0o755)

	w := webview2.NewWithOptions(webview2.WebViewOptions{
		Debug:     false,
		AutoFocus: true,
		DataPath:  dataPath,
		WindowOptions: webview2.WindowOptions{
			Title:  "AI NetGuard",
			Width:  1180,
			Height: 780,
			IconId: 1,
			Center: true,
		},
	})
	if w == nil {
		return fmt.Errorf("%s", i18n.Translate("WebView2 初始化失败（系统可能未安装 Edge WebView2 Runtime）"))
	}
	defer w.Destroy()

	hwnd := uintptr(w.Window())
	dw := &DesktopWindow{
		wv:   w,
		hwnd: hwnd,
	}

	enableDarkTitleBar(hwnd)
	installCloseToTrayHook(dw)

	if startMinimized {
		_, _, _ = procShowWindow.Call(hwnd, swHide)
	}

	if onReady != nil {
		onReady(dw)
	}

	w.Navigate(url)
	w.Run()
	return nil
}

func (d *DesktopWindow) Show() {
	if d == nil || d.wv == nil {
		return
	}
	d.wv.Dispatch(func() {
		_, _, _ = procShowWindow.Call(d.hwnd, swRestore)
		_, _, _ = procShowWindow.Call(d.hwnd, swShow)
		_, _, _ = procSetForegroundWin.Call(d.hwnd)
	})
}

func (d *DesktopWindow) Hide() {
	if d == nil || d.wv == nil {
		return
	}
	d.wv.Dispatch(func() {
		_, _, _ = procShowWindow.Call(d.hwnd, swHide)
	})
}

func (d *DesktopWindow) Quit() {
	if d == nil || d.wv == nil {
		return
	}
	d.forceQuit.Store(true)
	d.wv.Dispatch(func() {
		d.wv.Terminate()
	})
}

func webView2DataDir() string {
	base := stringsTrimOrDefault(os.Getenv("LOCALAPPDATA"), os.TempDir())
	return filepath.Join(base, "AINetGuard", "WebView2")
}

func stringsTrimOrDefault(s, fallback string) string {
	if s == "" {
		return fallback
	}
	return s
}

func enableDarkTitleBar(hwnd uintptr) {
	if hwnd == 0 {
		return
	}
	dark := int32(1)
	r, _, _ := procDwmSetWindowAttribute.Call(hwnd, dwmwaUseImmersiveDarkMode, uintptr(unsafe.Pointer(&dark)), 4)
	if r != 0 {
		_, _, _ = procDwmSetWindowAttribute.Call(hwnd, dwmwaUseImmersiveDarkModeOld, uintptr(unsafe.Pointer(&dark)), 4)
	}
}

func installCloseToTrayHook(dw *DesktopWindow) {
	if dw == nil || dw.hwnd == 0 {
		return
	}
	// GWLP_WNDPROC = -4 -> ^uintptr(3)
	const gwlpWndProc = ^uintptr(3)
	var origProc uintptr
	var adjustingSize bool
	cb := syscall.NewCallback(func(hwnd uintptr, msg uint32, wParam, lParam uintptr) uintptr {
		if msg == wmClose && !dw.forceQuit.Load() {
			_, _, _ = procShowWindow.Call(hwnd, swHide)
			return 0
		}
		ret, _, _ := procCallWindowProcW.Call(origProc, hwnd, uintptr(msg), wParam, lParam)
		if msg == wmSize && wParam != sizeMinimized && !adjustingSize {
			var rect winRect
			if r, _, _ := procGetWindowRect.Call(hwnd, uintptr(unsafe.Pointer(&rect))); r != 0 {
				w := rect.Right - rect.Left
				h := rect.Bottom - rect.Top
				if w > 0 && h > 0 && (w < minWindowWidth || h < minWindowHeight) {
					targetW := w
					targetH := h
					if targetW < minWindowWidth {
						targetW = minWindowWidth
					}
					if targetH < minWindowHeight {
						targetH = minWindowHeight
					}
					adjustingSize = true
					_, _, _ = procSetWindowPos.Call(
						hwnd,
						0,
						uintptr(rect.Left),
						uintptr(rect.Top),
						uintptr(targetW),
						uintptr(targetH),
						swpNoMove|swpNoZOrder|swpNoActivate,
					)
					adjustingSize = false
				}
			}
		}
		return ret
	})
	origProc, _, _ = procSetWindowLongPtrW.Call(dw.hwnd, gwlpWndProc, cb)
}
