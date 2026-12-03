package updater

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) {
	return f(r)
}

func TestCompareSemVer(t *testing.T) {
	cases := []struct {
		a, b string
		want int
	}{
		{"1.3.6", "1.3.5", 1},
		{"v1.3.6-win", "1.3.6", 0},
		{"1.3.5", "1.3.6", -1},
		{"1.4.0", "1.3.99", 1},
		{"1.3.6", "1.3.6-beta.1", 1},
		{"1.3.6-beta.2", "1.3.6-beta.1", 1},
	}
	for _, tc := range cases {
		if got := CompareSemVer(tc.a, tc.b); got != tc.want {
			t.Fatalf("CompareSemVer(%q, %q) = %d, want %d", tc.a, tc.b, got, tc.want)
		}
	}
}

func TestParseAndVerifySHA256(t *testing.T) {
	dir := t.TempDir()
	fp := filepath.Join(dir, "AINetGuard-v1.3.6-windows-amd64-setup.exe")
	payload := []byte("ai-netguard-setup-test-payload")
	if err := os.WriteFile(fp, payload, 0o644); err != nil {
		t.Fatal(err)
	}
	sum := sha256.Sum256(payload)
	hexSum := hex.EncodeToString(sum[:])

	sumsText := "\ufeff" + hexSum + "  AINetGuard-v1.3.6-windows-amd64-setup.exe\n" +
		"0000000000000000000000000000000000000000000000000000000000000000  other.zip\n"
	parsed := ParseSHA256Sums(sumsText)
	if parsed["AINetGuard-v1.3.6-windows-amd64-setup.exe"] != hexSum {
		t.Fatalf("parsed checksum mismatch: %+v", parsed)
	}
	if err := VerifyFileSHA256(fp, hexSum); err != nil {
		t.Fatalf("expected valid sha256, got: %v", err)
	}
	if err := VerifyFileSHA256(fp, "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"); err == nil {
		t.Fatalf("expected sha256 mismatch error")
	}
}

func TestSelectReleaseAsset(t *testing.T) {
	assets := []GHAsset{
		{Name: "AINetGuard-v1.3.6-windows-amd64-setup.exe", BrowserDownloadURL: "https://ex/setup.exe", Size: 100},
		{Name: "AINetGuard-v1.3.6-windows-amd64-portable.zip", BrowserDownloadURL: "https://ex/amd64.zip", Size: 90},
		{Name: "AINetGuard-v1.3.6-windows-arm64-portable.zip", BrowserDownloadURL: "https://ex/arm64.zip", Size: 80},
		{Name: "SHA256SUMS-windows.txt", BrowserDownloadURL: "https://ex/sums.txt", Size: 20},
	}

	a, kind, sums, ok := SelectReleaseAsset(assets, "amd64", true)
	if !ok || kind != "nsis" || a.Name != "AINetGuard-v1.3.6-windows-amd64-setup.exe" || sums == "" {
		t.Fatalf("amd64 installed select failed: %+v kind=%s sums=%s ok=%v", a, kind, sums, ok)
	}

	a, kind, _, ok = SelectReleaseAsset(assets, "amd64", false)
	if !ok || kind != "portable" || a.Name != "AINetGuard-v1.3.6-windows-amd64-portable.zip" {
		t.Fatalf("amd64 portable select failed: %+v kind=%s ok=%v", a, kind, ok)
	}

	a, kind, _, ok = SelectReleaseAsset(assets, "arm64", false)
	if !ok || kind != "portable" || a.Name != "AINetGuard-v1.3.6-windows-arm64-portable.zip" {
		t.Fatalf("arm64 select failed: %+v kind=%s ok=%v", a, kind, ok)
	}
}

func TestCheckNowMockGitHub(t *testing.T) {
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/repos/Denszh/ai-net-guard/releases/latest":
			_ = json.NewEncoder(w).Encode(ghRelease{
				TagName: "v1.3.6",
				HTMLURL: "https://github.com/Denszh/ai-net-guard/releases/tag/v1.3.6",
				Body:    "Added auto-updater",
				Assets: []GHAsset{
					{Name: "AINetGuard-v1.3.6-windows-amd64-setup.exe", BrowserDownloadURL: "https://example.com/setup.exe", Size: 1234},
					{Name: "SHA256SUMS-windows.txt", BrowserDownloadURL: "https://example.com/sums.txt", Size: 99},
				},
			})
		case "/repos/Denszh/ai-net-guard/releases":
			_ = json.NewEncoder(w).Encode([]ghRelease{
				{
					TagName:    "v1.4.0-beta.1",
					HTMLURL:    "https://github.com/Denszh/ai-net-guard/releases/tag/v1.4.0-beta.1",
					Prerelease: true,
					Assets: []GHAsset{
						{Name: "AINetGuard-v1.4.0-beta.1-windows-amd64-setup.exe", BrowserDownloadURL: "https://example.com/beta.exe", Size: 1500},
					},
				},
			})
		default:
			http.NotFound(w, r)
		}
	})
	tr := roundTripFunc(func(r *http.Request) (*http.Response, error) {
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, r)
		return rec.Result(), nil
	})

	installed := true
	mgr := NewManager(Options{
		CurrentVersion:  "1.3.5-win",
		APIBase:         "https://mock.github.local",
		GOARCH:          "amd64",
		Installed:       &installed,
		DirectTransport: tr,
	})
	st := mgr.CheckNow(true)
	if st.State != StateAvailable || st.LatestVersion != "1.3.6" || st.InstallKind != "nsis" {
		t.Fatalf("expected available v1.3.6 nsis, got %+v", st)
	}

	mgrUpToDate := NewManager(Options{
		CurrentVersion:  "1.3.6-win",
		APIBase:         "https://mock.github.local",
		GOARCH:          "amd64",
		Installed:       &installed,
		DirectTransport: tr,
	})
	st2 := mgrUpToDate.CheckNow(true)
	if st2.State != StateUpToDate {
		t.Fatalf("expected upToDate, got %+v", st2)
	}

	mgrBeta := NewManager(Options{
		CurrentVersion:  "1.3.6-win",
		APIBase:         "https://mock.github.local",
		GOARCH:          "amd64",
		Installed:       &installed,
		DirectTransport: tr,
		GetSettings:     func() (bool, bool) { return true, true },
	})
	st3 := mgrBeta.CheckNow(true)
	if st3.State != StateAvailable || st3.LatestVersion != "1.4.0-beta.1" {
		t.Fatalf("expected beta v1.4.0-beta.1, got %+v", st3)
	}
}

func TestBuildUpdateScripts(t *testing.T) {
	nsis := buildNSISUpdateScript(
		4321,
		`C:\Users\O'Brien\Temp\AINetGuard-setup.exe`,
		`C:\Users\O'Brien\AI NetGuard\AI-NetGuard.exe`,
		`C:\Users\O'Brien\Temp\updater.log`,
		`C:\Users\O'Brien\Temp\apply-update.ps1`,
	)
	for _, want := range []string{
		"$pidToWait = 4321",
		"Stop-Process -Id $pidToWait -Force",
		"Unblock-File",
		"updater.log",
		"ArgumentList '/S'",
		"O''Brien",
		"Start-Process -FilePath $target",
	} {
		if !strings.Contains(nsis, want) {
			t.Fatalf("NSIS update script missing %q:\n%s", want, nsis)
		}
	}

	portable := buildPortableUpdateScript(
		9876,
		`C:\Users\O'Brien\Temp\stage`,
		`C:\Users\O'Brien\Portable\AI NetGuard`,
		`C:\Users\O'Brien\Temp\portable.zip`,
		`C:\Users\O'Brien\Portable\AI NetGuard\AI-NetGuard.exe`,
		`C:\Users\O'Brien\Temp\updater.log`,
		`C:\Users\O'Brien\Temp\apply-update.ps1`,
	)
	for _, want := range []string{
		"$pidToWait = 9876",
		"Stop-Process -Id $pidToWait -Force",
		"updater.log",
		"Copy-WithRetry",
		"O''Brien",
		"Start-Process -FilePath $mainExe",
	} {
		if !strings.Contains(portable, want) {
			t.Fatalf("portable update script missing %q:\n%s", want, portable)
		}
	}
}
