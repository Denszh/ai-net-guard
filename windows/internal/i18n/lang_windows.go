//go:build windows

package i18n

import "syscall"

var (
	kernel32                 = syscall.NewLazyDLL("kernel32.dll")
	procGetUserDefaultUILang = kernel32.NewProc("GetUserDefaultUILanguage")
	englishOnce              = false
	englishValue             = false
)

// systemIsEnglish 根据 Windows 当前显示语言判断是否使用英文界面。
func systemIsEnglish() bool {
	if !englishOnce {
		lcid, _, _ := procGetUserDefaultUILang.Call()
		primary := lcid & 0x3ff
		englishValue = primary == 0x09 // LANG_ENGLISH
		englishOnce = true
	}
	return englishValue
}
