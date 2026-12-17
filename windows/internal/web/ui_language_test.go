package web

import (
	"encoding/json"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/Denszh/ai-net-guard/windows/internal/config"
	"github.com/Denszh/ai-net-guard/windows/internal/i18n"
)

func TestUILanguageEndpointPersistsAndApplies(t *testing.T) {
	t.Setenv("AINETGUARD_DATA_DIR", t.TempDir())
	t.Cleanup(func() { i18n.SetOverride("") })

	body := strings.NewReader(`{"language":"en"}`)
	req := httptest.NewRequest("POST", "/api/ui-language", body)
	req.Header.Set("Content-Type", "application/json")
	rec := httptest.NewRecorder()
	(&Server{}).handleUILanguage(rec, req)
	if rec.Code != 200 {
		t.Fatalf("POST status=%d body=%s", rec.Code, rec.Body.String())
	}
	var resp struct {
		OK       bool   `json:"ok"`
		Language string `json:"language"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if !resp.OK || resp.Language != "en" || !i18n.IsEnglish() {
		t.Fatalf("切英文失败: %+v", resp)
	}
	if got := config.LoadUILanguage(); got != "en" {
		t.Fatalf("语言未持久化: %q", got)
	}

	getReq := httptest.NewRequest("GET", "/api/ui-language", nil)
	getRec := httptest.NewRecorder()
	(&Server{}).handleUILanguage(getRec, getReq)
	if getRec.Code != 200 || !strings.Contains(getRec.Body.String(), `"language":"en"`) {
		t.Fatalf("GET 返回异常: %d %s", getRec.Code, getRec.Body.String())
	}
}
