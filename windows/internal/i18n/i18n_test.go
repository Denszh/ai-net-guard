package i18n

import "testing"

func TestTranslateWith(t *testing.T) {
	if got := TranslateWith("断网保护:开", false); got != "断网保护:开" {
		t.Fatalf("中文模式不应翻译: %q", got)
	}
	if got := TranslateWith("断网保护:开", true); got != "Kill Switch: On" {
		t.Fatalf("精确翻译失败: %q", got)
	}
	if got := TranslateWith("暂停:15m", true); got != "Paused: 15m" {
		t.Fatalf("模板数字翻译失败: %q", got)
	}
	if got := TranslateWith("AI NetGuard v1.3.20 已启动\n", true); got != "AI NetGuard v1.3.20 started\n" {
		t.Fatalf("含换行模板翻译失败: %q", got)
	}
	if got := TranslateWith("不存在的字符串 XYZ", true); got != "不存在的字符串 XYZ" {
		t.Fatalf("未知字符串应原样返回: %q", got)
	}
}

func TestTableValuesHaveNoChineseAndKeepPlaceholders(t *testing.T) {
	if len(enTable) < 200 {
		t.Fatalf("翻译表条目过少: %d", len(enTable))
	}
	for zh, en := range enTable {
		if en == "" {
			t.Fatalf("空译文: %q", zh)
		}
		zhPh, enPh := countPlaceholders(zh), countPlaceholders(en)
		if zhPh != enPh {
			t.Fatalf("占位符数量不一致: %q -> %q", zh, en)
		}
		for _, r := range en {
			if r >= 0x4e00 && r <= 0x9fff {
				t.Fatalf("译文仍含中文: %q -> %q", zh, en)
			}
		}
	}
}

func countPlaceholders(s string) int {
	n := 0
	for i := 0; i+2 < len(s); i++ {
		if s[i] == '{' && s[i+2] == '}' && s[i+1] >= '0' && s[i+1] <= '9' {
			n++
		}
	}
	return n
}

func TestLanguageOverride(t *testing.T) {
	t.Cleanup(func() { SetOverride("") })
	if got := NormalizeChoice("zh-cn"); got != "zh-Hans" {
		t.Fatalf("归一化中文失败: %q", got)
	}
	if got := NormalizeChoice("fr"); got != "" {
		t.Fatalf("未知语言应回退跟随系统: %q", got)
	}
	SetOverride("en")
	if !IsEnglish() || Translate("断网保护:开") != "Kill Switch: On" {
		t.Fatalf("手动切英文失败")
	}
	SetOverride("zh-Hans")
	if IsEnglish() || Translate("断网保护:开") != "断网保护:开" {
		t.Fatalf("手动切中文失败")
	}
	SetOverride("")
	if Override() != "" {
		t.Fatalf("清空覆盖失败")
	}
}
