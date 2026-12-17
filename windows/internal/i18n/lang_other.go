//go:build !windows

package i18n

import (
	"os"
	"strings"
)

// systemIsEnglish 在非 Windows 平台（测试/开发）按环境变量语言判断。
func systemIsEnglish() bool {
	for _, key := range []string{"LC_ALL", "LC_MESSAGES", "LANG"} {
		if v := strings.ToLower(os.Getenv(key)); v != "" {
			return strings.HasPrefix(v, "en")
		}
	}
	return false
}
