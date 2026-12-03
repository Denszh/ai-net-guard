package updater

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	DefaultRepoOwner = "Denszh"
	DefaultRepoName  = "ai-net-guard"
	DefaultAPIBase   = "https://api.github.com"
	DefaultWebBase   = "https://github.com"
)

type State string

const (
	StateIdle        State = "idle"
	StateChecking    State = "checking"
	StateUpToDate    State = "upToDate"
	StateAvailable   State = "available"
	StateDownloading State = "downloading"
	StateInstalling  State = "installing"
	StateError       State = "error"
)

type Status struct {
	State            State      `json:"state"`
	CurrentVersion   string     `json:"currentVersion"`
	LatestVersion    string     `json:"latestVersion,omitempty"`
	ReleaseNotes     string     `json:"releaseNotes,omitempty"`
	ReleaseURL       string     `json:"releaseURL,omitempty"`
	AssetName        string     `json:"assetName,omitempty"`
	AssetURL         string     `json:"assetURL,omitempty"`
	AssetSize        int64      `json:"assetSize,omitempty"`
	InstallKind      string     `json:"installKind,omitempty"`
	DownloadProgress float64    `json:"downloadProgress"`
	SHA256Verified   bool       `json:"sha256Verified"`
	ChecksumURL      string     `json:"checksumURL,omitempty"`
	Error            string     `json:"error,omitempty"`
	LastCheckedAt    *time.Time `json:"lastCheckedAt,omitempty"`
}

type GHAsset struct {
	Name               string `json:"name"`
	BrowserDownloadURL string `json:"browser_download_url"`
	Size               int64  `json:"size"`
}

type ghRelease struct {
	TagName    string    `json:"tag_name"`
	Name       string    `json:"name"`
	Body       string    `json:"body"`
	HTMLURL    string    `json:"html_url"`
	Prerelease bool      `json:"prerelease"`
	Draft      bool      `json:"draft"`
	Assets     []GHAsset `json:"assets"`
}

type Options struct {
	CurrentVersion  string
	RepoOwner       string
	RepoName        string
	APIBase         string
	WebBase         string
	GOARCH          string
	Installed       *bool
	DirectTransport http.RoundTripper
	GetProxy        func() (host string, port int, open bool)
	GetSettings     func() (autoCheck bool, receiveBeta bool)
	OnChange        func(Status)
	OnUpdateFound   func(Status)
	OnRequestQuit   func()
}

type Manager struct {
	mu             sync.Mutex
	opts           Options
	status         Status
	notifiedTag    string
	isInstalled    bool
	goarch         string
	apiBase        string
	webBase        string
	repoOwner      string
	repoName       string
	currentVersion string
}

func NewManager(opts Options) *Manager {
	owner := strings.TrimSpace(opts.RepoOwner)
	if owner == "" {
		owner = DefaultRepoOwner
	}
	repo := strings.TrimSpace(opts.RepoName)
	if repo == "" {
		repo = DefaultRepoName
	}
	apiBase := strings.TrimRight(strings.TrimSpace(opts.APIBase), "/")
	if apiBase == "" {
		apiBase = DefaultAPIBase
	}
	webBase := strings.TrimRight(strings.TrimSpace(opts.WebBase), "/")
	if webBase == "" {
		webBase = DefaultWebBase
	}
	arch := strings.TrimSpace(opts.GOARCH)
	if arch == "" {
		arch = runtime.GOARCH
	}
	installed := IsInstalledLayout()
	if opts.Installed != nil {
		installed = *opts.Installed
	}
	cur := NormalizeVersion(opts.CurrentVersion)
	return &Manager{
		opts:           opts,
		isInstalled:    installed,
		goarch:         arch,
		apiBase:        apiBase,
		webBase:        webBase,
		repoOwner:      owner,
		repoName:       repo,
		currentVersion: cur,
		status: Status{
			State:          StateIdle,
			CurrentVersion: cur,
		},
	}
}

func (m *Manager) Status() Status {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.status
}

func (m *Manager) setStatus(st Status) {
	m.mu.Lock()
	m.status = st
	m.mu.Unlock()
	if m.opts.OnChange != nil {
		m.opts.OnChange(st)
	}
}

// StartBackground 启动后延迟 8 秒进行首次静默检查，随后每 6 小时检查一次。
func (m *Manager) StartBackground(stopCh <-chan struct{}) {
	timer := time.NewTimer(8 * time.Second)
	defer timer.Stop()

	select {
	case <-stopCh:
		return
	case <-timer.C:
		autoCheck := true
		if m.opts.GetSettings != nil {
			autoCheck, _ = m.opts.GetSettings()
		}
		if autoCheck {
			m.CheckNow(false)
		}
	}

	ticker := time.NewTicker(6 * time.Hour)
	defer ticker.Stop()
	for {
		select {
		case <-stopCh:
			return
		case <-ticker.C:
			autoCheck := true
			if m.opts.GetSettings != nil {
				autoCheck, _ = m.opts.GetSettings()
			}
			if autoCheck {
				m.CheckNow(false)
			}
		}
	}
}

func (m *Manager) CheckNow(manual bool) Status {
	m.mu.Lock()
	if m.status.State == StateDownloading || m.status.State == StateInstalling || m.status.State == StateChecking {
		cur := m.status
		m.mu.Unlock()
		return cur
	}
	prev := m.status
	prev.State = StateChecking
	prev.Error = ""
	m.status = prev
	m.mu.Unlock()
	if m.opts.OnChange != nil {
		m.opts.OnChange(prev)
	}

	receiveBeta := false
	if m.opts.GetSettings != nil {
		_, receiveBeta = m.opts.GetSettings()
	}

	rel, err := m.fetchTargetRelease(receiveBeta)
	now := time.Now()
	if err != nil {
		st := Status{
			State:          StateError,
			CurrentVersion: m.currentVersion,
			Error:          err.Error(),
			LastCheckedAt:  &now,
		}
		m.setStatus(st)
		return st
	}

	latest := NormalizeVersion(rel.TagName)
	if CompareSemVer(latest, m.currentVersion) <= 0 {
		st := Status{
			State:          StateUpToDate,
			CurrentVersion: m.currentVersion,
			LatestVersion:  latest,
			ReleaseURL:     rel.HTMLURL,
			LastCheckedAt:  &now,
		}
		m.setStatus(st)
		return st
	}

	asset, installKind, checksumURL, ok := SelectReleaseAsset(rel.Assets, m.goarch, m.isInstalled)
	if !ok {
		st := Status{
			State:          StateError,
			CurrentVersion: m.currentVersion,
			LatestVersion:  latest,
			ReleaseURL:     rel.HTMLURL,
			Error:          fmt.Sprintf("已发布 v%s，但未找到匹配 Windows/%s 的安装包", latest, m.goarch),
			LastCheckedAt:  &now,
		}
		m.setStatus(st)
		return st
	}

	st := Status{
		State:          StateAvailable,
		CurrentVersion: m.currentVersion,
		LatestVersion:  latest,
		ReleaseNotes:   strings.TrimSpace(rel.Body),
		ReleaseURL:     rel.HTMLURL,
		AssetName:      asset.Name,
		AssetURL:       asset.BrowserDownloadURL,
		AssetSize:      asset.Size,
		InstallKind:    installKind,
		ChecksumURL:    checksumURL,
		LastCheckedAt:  &now,
	}
	m.setStatus(st)

	if !manual {
		m.mu.Lock()
		shouldNotify := m.notifiedTag != latest
		if shouldNotify {
			m.notifiedTag = latest
		}
		m.mu.Unlock()
		if shouldNotify && m.opts.OnUpdateFound != nil {
			m.opts.OnUpdateFound(st)
		}
	}
	return st
}

// StartDownloadAndInstall 验证当前存在可用更新后，异步执行下载、SHA-256 校验、静默覆盖安装并请求退出当前进程。
func (m *Manager) StartDownloadAndInstall() error {
	m.mu.Lock()
	st := m.status
	if st.State == StateDownloading || st.State == StateInstalling {
		m.mu.Unlock()
		return fmt.Errorf("更新正在进行中")
	}
	if st.AssetURL == "" || st.AssetName == "" {
		m.mu.Unlock()
		return fmt.Errorf("当前没有可安装的更新，请先检查更新")
	}
	st.State = StateDownloading
	st.DownloadProgress = 0
	st.SHA256Verified = false
	st.Error = ""
	m.status = st
	m.mu.Unlock()

	if m.opts.OnChange != nil {
		m.opts.OnChange(st)
	}

	go m.runDownloadAndInstall(st)
	return nil
}

func (m *Manager) runDownloadAndInstall(st Status) {
	fail := func(msg string) {
		st.State = StateError
		st.Error = msg
		m.setStatus(st)
	}

	updateDir := filepath.Join(os.TempDir(), "AINetGuardUpdate")
	if err := os.MkdirAll(updateDir, 0o755); err != nil {
		fail("创建更新临时目录失败: " + err.Error())
		return
	}
	targetPath := filepath.Join(updateDir, filepath.Base(st.AssetName))
	_ = os.Remove(targetPath)

	if err := m.downloadFile(st.AssetURL, targetPath, st.AssetSize, func(pct float64) {
		m.mu.Lock()
		cur := m.status
		if cur.State == StateDownloading {
			cur.DownloadProgress = pct
			m.status = cur
		}
		m.mu.Unlock()
		if m.opts.OnChange != nil {
			m.opts.OnChange(cur)
		}
	}); err != nil {
		_ = os.Remove(targetPath)
		fail("下载安装包失败: " + err.Error())
		return
	}

	if st.ChecksumURL != "" {
		sumsBody, err := m.fetchBytes(st.ChecksumURL, 20*time.Second)
		if err != nil {
			_ = os.Remove(targetPath)
			fail("获取 SHA256 校验清单失败: " + err.Error())
			return
		}
		sums := ParseSHA256Sums(string(sumsBody))
		if expected, ok := sums[filepath.Base(st.AssetName)]; ok {
			if err := VerifyFileSHA256(targetPath, expected); err != nil {
				_ = os.Remove(targetPath)
				fail(err.Error())
				return
			}
			st.SHA256Verified = true
		}
	}

	st.State = StateInstalling
	st.DownloadProgress = 1.0
	m.setStatus(st)

	if err := applyUpdate(targetPath, st.InstallKind); err != nil {
		fail("启动安装升级程序失败: " + err.Error())
		return
	}

	time.Sleep(350 * time.Millisecond)
	if m.opts.OnRequestQuit != nil {
		m.opts.OnRequestQuit()
	}
}

func (m *Manager) fetchTargetRelease(receiveBeta bool) (*ghRelease, error) {
	if !receiveBeta {
		endpoint := fmt.Sprintf("%s/repos/%s/%s/releases/latest", m.apiBase, m.repoOwner, m.repoName)
		body, err := m.fetchBytes(endpoint, 15*time.Second)
		if err != nil {
			if webRel, webErr := m.fetchLatestReleaseViaWebRedirect(); webErr == nil {
				return webRel, nil
			}
			return nil, err
		}
		var rel ghRelease
		if err := json.Unmarshal(body, &rel); err != nil {
			if webRel, webErr := m.fetchLatestReleaseViaWebRedirect(); webErr == nil {
				return webRel, nil
			}
			return nil, fmt.Errorf("解析 GitHub Release 失败: %w", err)
		}
		return &rel, nil
	}

	endpoint := fmt.Sprintf("%s/repos/%s/%s/releases?per_page=10", m.apiBase, m.repoOwner, m.repoName)
	body, err := m.fetchBytes(endpoint, 15*time.Second)
	if err != nil {
		return nil, err
	}
	var list []ghRelease
	if err := json.Unmarshal(body, &list); err != nil {
		return nil, fmt.Errorf("解析 GitHub Releases 列表失败: %w", err)
	}
	for i := range list {
		if !list[i].Draft {
			return &list[i], nil
		}
	}
	return nil, fmt.Errorf("未找到已发布的版本")
}

func (m *Manager) fetchLatestReleaseViaWebRedirect() (*ghRelease, error) {
	endpoint := fmt.Sprintf("%s/%s/%s/releases/latest", m.webBase, m.repoOwner, m.repoName)
	resp, err := m.doHTTPWithRedirect(endpoint, 15*time.Second, false)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 300 || resp.StatusCode >= 400 {
		return nil, fmt.Errorf("GitHub 页面跳转状态异常: HTTP %d", resp.StatusCode)
	}
	loc := strings.TrimSpace(resp.Header.Get("Location"))
	if idx := strings.IndexAny(loc, "?#"); idx >= 0 {
		loc = loc[:idx]
	}
	const marker = "/releases/tag/"
	idx := strings.Index(loc, marker)
	if idx < 0 {
		return nil, fmt.Errorf("未从跳转地址解析到版本标签: %s", loc)
	}
	tag := strings.Trim(loc[idx+len(marker):], "/")
	ver := NormalizeVersion(tag)
	if tag == "" || ver == "" {
		return nil, fmt.Errorf("无效的版本标签: %s", tag)
	}
	dlBase := fmt.Sprintf("%s/%s/%s/releases/download/%s", m.webBase, m.repoOwner, m.repoName, tag)
	return &ghRelease{
		TagName: tag,
		Name:    tag,
		HTMLURL: fmt.Sprintf("%s/%s/%s/releases/tag/%s", m.webBase, m.repoOwner, m.repoName, tag),
		Assets: []GHAsset{
			{
				Name:               fmt.Sprintf("AINetGuard-v%s-windows-amd64-setup.exe", ver),
				BrowserDownloadURL: fmt.Sprintf("%s/AINetGuard-v%s-windows-amd64-setup.exe", dlBase, ver),
			},
			{
				Name:               fmt.Sprintf("AINetGuard-v%s-windows-amd64-portable.zip", ver),
				BrowserDownloadURL: fmt.Sprintf("%s/AINetGuard-v%s-windows-amd64-portable.zip", dlBase, ver),
			},
			{
				Name:               fmt.Sprintf("AINetGuard-v%s-windows-arm64-portable.zip", ver),
				BrowserDownloadURL: fmt.Sprintf("%s/AINetGuard-v%s-windows-arm64-portable.zip", dlBase, ver),
			},
			{
				Name:               "SHA256SUMS-windows.txt",
				BrowserDownloadURL: fmt.Sprintf("%s/SHA256SUMS-windows.txt", dlBase),
			},
		},
	}, nil
}

func (m *Manager) doHTTP(reqURL string, timeout time.Duration) (*http.Response, error) {
	return m.doHTTPWithRedirect(reqURL, timeout, true)
}

func (m *Manager) doHTTPWithRedirect(reqURL string, timeout time.Duration, followRedirects bool) (*http.Response, error) {
	makeReq := func() (*http.Request, error) {
		req, err := http.NewRequest(http.MethodGet, reqURL, nil)
		if err != nil {
			return nil, err
		}
		req.Header.Set("User-Agent", "AINetGuard-Windows/"+m.currentVersion)
		if followRedirects {
			req.Header.Set("Accept", "application/vnd.github+json")
		}
		return req, nil
	}

	var checkRedir func(*http.Request, []*http.Request) error
	if !followRedirects {
		checkRedir = func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		}
	}

	proxyRejectedStatus := 0
	if m.opts.GetProxy != nil {
		host, port, open := m.opts.GetProxy()
		if open && host != "" && port > 0 {
			if pURL, err := url.Parse(fmt.Sprintf("http://%s:%d", host, port)); err == nil {
				if req, err := makeReq(); err == nil {
					pc := &http.Client{
						Timeout:       timeout,
						Transport:     &http.Transport{Proxy: http.ProxyURL(pURL)},
						CheckRedirect: checkRedir,
					}
					if resp, err := pc.Do(req); err == nil {
						if resp.StatusCode >= 200 && resp.StatusCode < 400 {
							return resp, nil
						}
						// Shared proxy IPs frequently hit GitHub 403/429 rate limits; fall back to direct.
						if resp.StatusCode == http.StatusForbidden || resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode >= 500 {
							proxyRejectedStatus = resp.StatusCode
							_ = resp.Body.Close()
						} else {
							return resp, nil
						}
					}
				}
			}
		}
	}

	req, err := makeReq()
	if err != nil {
		return nil, err
	}
	var tr http.RoundTripper = &http.Transport{Proxy: nil}
	if m.opts.DirectTransport != nil {
		tr = m.opts.DirectTransport
	}
	dc := &http.Client{
		Timeout:       timeout,
		Transport:     tr,
		CheckRedirect: checkRedir,
	}
	resp, err := dc.Do(req)
	if err != nil && proxyRejectedStatus != 0 {
		return nil, fmt.Errorf("代理返回 HTTP %d 且直连失败: %w", proxyRejectedStatus, err)
	}
	return resp, err
}

func (m *Manager) fetchBytes(reqURL string, timeout time.Duration) ([]byte, error) {
	resp, err := m.doHTTP(reqURL, timeout)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusForbidden || resp.StatusCode == http.StatusTooManyRequests {
		return nil, fmt.Errorf("GitHub 接口限流 (HTTP %d)，请切换代理节点或稍后重试", resp.StatusCode)
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	return io.ReadAll(io.LimitReader(resp.Body, 4*1024*1024))
}

func (m *Manager) downloadFile(reqURL, dstPath string, expectedSize int64, onProgress func(float64)) error {
	resp, err := m.doHTTP(reqURL, 3*time.Minute)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("HTTP %d", resp.StatusCode)
	}

	total := resp.ContentLength
	if total <= 0 {
		total = expectedSize
	}

	f, err := os.Create(dstPath)
	if err != nil {
		return err
	}
	defer f.Close()

	buf := make([]byte, 32*1024)
	var written int64
	lastReport := time.Now()

	for {
		n, readErr := resp.Body.Read(buf)
		if n > 0 {
			if _, wErr := f.Write(buf[:n]); wErr != nil {
				return wErr
			}
			written += int64(n)
			if total > 0 && time.Since(lastReport) >= 120*time.Millisecond {
				pct := float64(written) / float64(total)
				if pct > 0.99 {
					pct = 0.99
				}
				if onProgress != nil {
					onProgress(pct)
				}
				lastReport = time.Now()
			}
		}
		if readErr == io.EOF {
			break
		}
		if readErr != nil {
			return readErr
		}
	}
	if onProgress != nil {
		onProgress(1.0)
	}
	return nil
}

func NormalizeVersion(v string) string {
	s := strings.TrimSpace(v)
	s = strings.TrimPrefix(strings.TrimPrefix(s, "v"), "V")
	s = strings.TrimSuffix(s, "-win")
	return strings.TrimSpace(s)
}

func CompareSemVer(a, b string) int {
	paCore, paPre := splitSemVer(NormalizeVersion(a))
	pbCore, pbPre := splitSemVer(NormalizeVersion(b))

	for i := 0; i < 3; i++ {
		if paCore[i] < pbCore[i] {
			return -1
		}
		if paCore[i] > pbCore[i] {
			return 1
		}
	}

	if paPre == "" && pbPre == "" {
		return 0
	}
	if paPre == "" {
		return 1
	}
	if pbPre == "" {
		return -1
	}
	return comparePreRelease(paPre, pbPre)
}

func splitSemVer(v string) ([3]int, string) {
	var core [3]int
	main := v
	pre := ""
	if idx := strings.IndexByte(v, '-'); idx >= 0 {
		main = v[:idx]
		pre = v[idx+1:]
	}
	parts := strings.Split(main, ".")
	for i := 0; i < 3 && i < len(parts); i++ {
		if n, err := strconv.Atoi(parts[i]); err == nil {
			core[i] = n
		}
	}
	return core, pre
}

func comparePreRelease(a, b string) int {
	ap := strings.Split(a, ".")
	bp := strings.Split(b, ".")
	n := len(ap)
	if len(bp) > n {
		n = len(bp)
	}
	for i := 0; i < n; i++ {
		if i >= len(ap) {
			return -1
		}
		if i >= len(bp) {
			return 1
		}
		ai, aErr := strconv.Atoi(ap[i])
		bi, bErr := strconv.Atoi(bp[i])
		if aErr == nil && bErr == nil {
			if ai < bi {
				return -1
			}
			if ai > bi {
				return 1
			}
			continue
		}
		if ap[i] < bp[i] {
			return -1
		}
		if ap[i] > bp[i] {
			return 1
		}
	}
	return 0
}

func ParseSHA256Sums(content string) map[string]string {
	out := map[string]string{}
	content = strings.TrimPrefix(content, "\ufeff")
	for _, line := range strings.Split(content, "\n") {
		fields := strings.Fields(strings.TrimSpace(line))
		if len(fields) < 2 {
			continue
		}
		sum := strings.ToLower(strings.TrimSpace(fields[0]))
		name := strings.TrimPrefix(strings.TrimSpace(fields[len(fields)-1]), "*")
		if len(sum) == 64 && name != "" {
			out[filepath.Base(name)] = sum
		}
	}
	return out
}

func VerifyFileSHA256(filePath, expectedHex string) error {
	f, err := os.Open(filePath)
	if err != nil {
		return fmt.Errorf("打开下载文件进行校验失败: %w", err)
	}
	defer f.Close()

	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return fmt.Errorf("读取下载文件校验失败: %w", err)
	}
	actual := hex.EncodeToString(h.Sum(nil))
	if !strings.EqualFold(actual, strings.TrimSpace(expectedHex)) {
		return fmt.Errorf("SHA-256 校验失败（期望 %s，实际 %s），已中止安装", expectedHex[:12], actual[:12])
	}
	return nil
}

func SelectReleaseAsset(assets []GHAsset, goarch string, isInstalled bool) (asset GHAsset, installKind string, checksumURL string, ok bool) {
	arch := strings.ToLower(strings.TrimSpace(goarch))
	if arch == "" {
		arch = "amd64"
	}

	var setupAsset, portableAsset *GHAsset
	for i := range assets {
		a := &assets[i]
		low := strings.ToLower(a.Name)
		if low == "sha256sums-windows.txt" {
			checksumURL = a.BrowserDownloadURL
		}
		if arch == "arm64" {
			if strings.Contains(low, "windows-arm64") && strings.HasSuffix(low, ".zip") {
				portableAsset = a
			}
			continue
		}
		if strings.Contains(low, "windows-amd64") && strings.HasSuffix(low, "-setup.exe") {
			setupAsset = a
		} else if strings.Contains(low, "windows-amd64") && strings.HasSuffix(low, ".zip") {
			portableAsset = a
		}
	}

	if arch == "arm64" {
		if portableAsset != nil {
			return *portableAsset, "portable", checksumURL, true
		}
		return GHAsset{}, "", checksumURL, false
	}

	if isInstalled {
		if setupAsset != nil {
			return *setupAsset, "nsis", checksumURL, true
		}
		if portableAsset != nil {
			return *portableAsset, "portable", checksumURL, true
		}
	} else {
		if portableAsset != nil {
			return *portableAsset, "portable", checksumURL, true
		}
		if setupAsset != nil {
			return *setupAsset, "nsis", checksumURL, true
		}
	}
	return GHAsset{}, "", checksumURL, false
}
