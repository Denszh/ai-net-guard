package i18n

import (
	"regexp"
	"strings"
	"sync"
)

type template struct {
	re  *regexp.Regexp
	eng string
}

var (
	once      sync.Once
	templates []template
)

func buildTemplates() {
	once.Do(func() {
		for zh, eng := range enTable {
			if !strings.Contains(zh, "{") {
				continue
			}
			parts := strings.Split(zh, "{")
			var b strings.Builder
			b.WriteString("^")
			b.WriteString(regexp.QuoteMeta(parts[0]))
			for _, part := range parts[1:] {
				idx := strings.Index(part, "}")
				if idx < 0 {
					b.WriteString(regexp.QuoteMeta("{" + part))
					continue
				}
				b.WriteString("(.*?)")
				b.WriteString(regexp.QuoteMeta(part[idx+1:]))
			}
			b.WriteString("$")
			re, err := regexp.Compile("(?s)" + b.String())
			if err != nil {
				continue
			}
			templates = append(templates, template{re: re, eng: eng})
		}
	})
}

// Translate 把界面中文字符串翻成英文；非英文系统或查不到译文时原样返回。
func Translate(zh string) string {
	return TranslateWith(zh, IsEnglish())
}

// TranslateWith 按指定语言开关翻译，便于测试。
func TranslateWith(zh string, english bool) string {
	if !english || zh == "" {
		return zh
	}
	if v, ok := enTable[zh]; ok {
		return v
	}
	buildTemplates()
	for _, tpl := range templates {
		if m := tpl.re.FindStringSubmatch(zh); m != nil {
			out := tpl.eng
			for i := len(m) - 1; i >= 1; i-- {
				out = strings.ReplaceAll(out, "{"+itoa(i-1)+"}", m[i])
			}
			return out
		}
	}
	return zh
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	var buf [8]byte
	i := len(buf)
	for n > 0 {
		i--
		buf[i] = byte('0' + n%10)
		n /= 10
	}
	return string(buf[i:])
}
