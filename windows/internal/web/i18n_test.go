package web

import (
	"net/http/httptest"
	"strings"
	"testing"
)

func TestI18nJSHandlerServesEnglishTable(t *testing.T) {
	rec := httptest.NewRecorder()
	req := httptest.NewRequest("GET", "/i18n.js", nil)
	(&Server{}).handleI18nJS(rec, req)
	if rec.Code != 200 {
		t.Fatalf("status=%d", rec.Code)
	}
	if ct := rec.Header().Get("Content-Type"); !strings.Contains(ct, "javascript") {
		t.Fatalf("content-type=%q", ct)
	}
	body := rec.Body.String()
	if !strings.Contains(body, "Network Kill Switch: On") || !strings.Contains(body, "navigator.language") {
		t.Fatalf("i18n.js 缺少翻译表或语言检测")
	}
	if !strings.Contains(body, "Contact Email (Optional)") {
		t.Fatalf("i18n.js 缺少联系邮箱英文翻译")
	}
	htmlBytes, err := staticFS.ReadFile("static/index.html")
	if err != nil {
		t.Fatalf("读取 static/index.html 失败: %v", err)
	}
	html := string(htmlBytes)
	if !strings.Contains(html, `id="fbEmail"`) || !strings.Contains(html, "## 联系邮箱") {
		t.Fatalf("static/index.html 缺少反馈联系邮箱输入框或提交段落")
	}
}
