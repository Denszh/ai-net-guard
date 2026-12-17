package config

import (
	"os"
	"path/filepath"
	"strings"

	"github.com/Denszh/ai-net-guard/windows/internal/i18n"
)

// UILanguagePath 保存界面语言偏好（空 = 跟随系统，zh-Hans，en）。
// 独立于 config.json，避免网页保存设置时覆盖语言选择。
func UILanguagePath() string {
	return filepath.Join(AppSupportDir(), "ui-language.txt")
}

func LoadUILanguage() string {
	data, err := os.ReadFile(UILanguagePath())
	if err != nil {
		return ""
	}
	return i18n.NormalizeChoice(strings.TrimSpace(string(data)))
}

func SaveUILanguage(choice string) error {
	dir := AppSupportDir()
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	return os.WriteFile(UILanguagePath(), []byte(i18n.NormalizeChoice(choice)), 0o644)
}
