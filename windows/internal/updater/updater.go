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
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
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

type ChangelogItem struct {
	Category string `json:"category"`
	Text     string `json:"text"`
	Version  string `json:"version"`
}

type ChangelogSummary struct {
	FromVersion  string          `json:"fromVersion"`
	ToVersion    string          `json:"toVersion"`
	VersionCount int             `json:"versionCount"`
	VersionRange string          `json:"versionRange"`
	Items        []ChangelogItem `json:"items"`
}

type Status struct {
	State            State             `json:"state"`
	CurrentVersion   string            `json:"currentVersion"`
	LatestVersion    string            `json:"latestVersion,omitempty"`
	ReleaseNotes     string            `json:"releaseNotes,omitempty"`
	ReleaseURL       string            `json:"releaseURL,omitempty"`
	AssetName        string            `json:"assetName,omitempty"`
	AssetURL         string            `json:"assetURL,omitempty"`
	AssetSize        int64             `json:"assetSize,omitempty"`
	InstallKind      string            `json:"installKind,omitempty"`
	DownloadProgress float64           `json:"downloadProgress"`
	SHA256Verified   bool              `json:"sha256Verified"`
	ChecksumURL      string            `json:"checksumURL,omitempty"`
	Error            string            `json:"error,omitempty"`
	LastCheckedAt    *time.Time        `json:"lastCheckedAt,omitempty"`
	Changelog        *ChangelogSummary `json:"changelog,omitempty"`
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
			Changelog:      BuildChangelogSummary(cur, nil, nil),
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

	rel, recentList, err := m.fetchRecentReleases(receiveBeta)
	now := time.Now()
	if err != nil {
		st := Status{
			State:          StateError,
			CurrentVersion: m.currentVersion,
			Error:          err.Error(),
			LastCheckedAt:  &now,
			Changelog:      BuildChangelogSummary(m.currentVersion, nil, nil),
		}
		m.setStatus(st)
		return st
	}

	latest := NormalizeVersion(rel.TagName)
	changelog := BuildChangelogSummary(m.currentVersion, recentList, rel)
	if CompareSemVer(latest, m.currentVersion) <= 0 {
		st := Status{
			State:          StateUpToDate,
			CurrentVersion: m.currentVersion,
			LatestVersion:  latest,
			ReleaseURL:     rel.HTMLURL,
			LastCheckedAt:  &now,
			Changelog:      changelog,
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
			Changelog:      changelog,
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
		Changelog:      changelog,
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

func (m *Manager) fetchRecentReleases(receiveBeta bool) (*ghRelease, []ghRelease, error) {
	listEndpoint := fmt.Sprintf("%s/repos/%s/%s/releases?per_page=15", m.apiBase, m.repoOwner, m.repoName)
	body, err := m.fetchBytes(listEndpoint, 15*time.Second)
	var eligible []ghRelease
	if err == nil {
		var list []ghRelease
		if uErr := json.Unmarshal(body, &list); uErr == nil {
			for i := range list {
				if list[i].Draft {
					continue
				}
				if list[i].Prerelease && !receiveBeta {
					continue
				}
				eligible = append(eligible, list[i])
			}
		}
	}
	if len(eligible) > 0 {
		target := eligible[0]
		return &target, eligible, nil
	}

	if !receiveBeta {
		latestEndpoint := fmt.Sprintf("%s/repos/%s/%s/releases/latest", m.apiBase, m.repoOwner, m.repoName)
		latestBody, lErr := m.fetchBytes(latestEndpoint, 15*time.Second)
		if lErr == nil {
			var rel ghRelease
			if uErr := json.Unmarshal(latestBody, &rel); uErr == nil && rel.TagName != "" {
				return &rel, []ghRelease{rel}, nil
			}
		}
		if webRel, webErr := m.fetchLatestReleaseViaWebRedirect(); webErr == nil {
			return webRel, []ghRelease{*webRel}, nil
		}
		if err != nil {
			return nil, nil, err
		}
		if lErr != nil {
			return nil, nil, lErr
		}
	}

	if webRel, webErr := m.fetchLatestReleaseViaWebRedirect(); webErr == nil {
		return webRel, []ghRelease{*webRel}, nil
	}

	if err != nil {
		return nil, nil, err
	}
	return nil, nil, fmt.Errorf("未找到已发布的版本")
}

var curatedChineseNotes = map[string][]ChangelogItem{
	"1.3.23": {
		{Category: "修复", Text: "修复部分应用在运行中仍显示「空闲」或「未运行」的问题。", Version: "1.3.23"},
		{Category: "修复", Text: "修复开启 BetterDisplay 滤镜时点击弹窗外部无法自动收起的问题。", Version: "1.3.23"},
	},
	"1.3.21": {
		{Category: "新功能", Text: "可以在应用内切换界面语言。", Version: "1.3.21"},
	},
	"1.3.20": {
		{Category: "新功能", Text: "界面跟随系统语言切换英文。", Version: "1.3.20"},
	},
	"1.3.19": {
		{Category: "改进", Text: "可以给现有规则补上 no-resolve，减少 DNS 泄露。", Version: "1.3.19"},
	},
	"1.3.18": {
		{Category: "改进", Text: "优化进程与代理监听端口采集缓存，无监控应用运行时跳过连接表扫描，显著降低后台轮询 CPU 占用。", Version: "1.3.18"},
		{Category: "改进", Text: "最小化到系统托盘或窗口隐藏时自动暂停前端事件流与离屏重绘，仅渲染当前激活标签页。", Version: "1.3.18"},
	},
	"1.3.17": {
		{Category: "修复", Text: "修复「AI 会话统计」在较大的 Claude / Codex 会话记录下持续占用 CPU、内存升高的问题。", Version: "1.3.17"},
		{Category: "改进", Text: "优化会话统计的刷新方式：只处理新增内容，记录未变化时不再重复读取；刷新间隔调整为 60 秒。", Version: "1.3.17"},
	},
	"1.3.16": {
		{Category: "新功能", Text: "流量统计新增时间范围选择（今日 / 近 7 天 / 近 30 天 / 自定义起止日期），历史统计记录保留周期扩展至 90 天。", Version: "1.3.16"},
		{Category: "改进", Text: "桌面主窗口新增最小尺寸保护（900×640），防止缩放过小时界面元素挤压错位。", Version: "1.3.16"},
		{Category: "改进", Text: "同步对齐 v1.3.16 版本号与更新说明。", Version: "1.3.16"},
	},
	"1.3.15": {
		{Category: "新功能", Text: "新增 Windows 一键终端安装脚本，支持自动下载校验并配置桌面图标与命令行。", Version: "1.3.15"},
		{Category: "改进", Text: "优化 DNS 防泄露双路径检测与分流建议，避免影响国内网站与企业内网；住宅 IP 节点生成器默认直连，按需勾选前置中转并自动适配客户端格式。", Version: "1.3.15"},
		{Category: "改进", Text: "优化标签页布局并加入一键点亮 GitHub Star 与问题反馈入口，反馈类型精简为「Bug 反馈 / 功能建议」。", Version: "1.3.15"},
		{Category: "修复", Text: "修复未监控 Claude 时安全体检评分无法达到 100 分的问题，以及调整监控应用瞬间残留旧采样引发的直连误报。", Version: "1.3.15"},
	},
	"1.3.14": {
		{Category: "新功能", Text: "安全体检新增「DNS 防泄露」环境建议，检测国内 DNS 解析出口并提供一键整改指引（不扣核心评分）。", Version: "1.3.14"},
		{Category: "新功能", Text: "安全体检新增「时区一致性」环境建议，按 UTC 偏移比对本地与出口地区时区并提供快捷设置入口。", Version: "1.3.14"},
		{Category: "改进", Text: "点击「刷新体检」时自动同步刷新出口节点、DNS 与时区状态。", Version: "1.3.14"},
	},
	"1.3.13": {
		{Category: "新功能", Text: "区分展示「部分 TUN」与「仅 TUN」状态，清楚列出已验证显式代理与仍走 TUN 的进程，并提供一键「允许 TUN 兜底」。", Version: "1.3.13"},
		{Category: "新功能", Text: "安全闸门代理升级为 HTTP CONNECT 与 SOCKS5 混合监听入口，支持端口回环冲突检测与 TUN 共存提示。", Version: "1.3.13"},
	},
	"1.3.12": {
		{Category: "新功能", Text: "新增「每次新建连接实时核验 (0 缓存)」模式，防止代理商后台秒换 IP 漏检，并支持一键经安全闸门重启 Claude 桌面版。", Version: "1.3.12"},
		{Category: "改进", Text: "新增 Crown (`crown-cli`) 代理识别，设置中新增「关于」、更新清单与脱敏问题反馈入口，安全闸门卡片支持折叠。", Version: "1.3.12"},
	},
	"1.3.11": {
		{Category: "新功能", Text: "新增「安全闸门代理」，节点换 IP 时提前拦截新请求并断开旧连接，防止漏连。", Version: "1.3.11"},
		{Category: "新功能", Text: "原生支持纯 TUN 代理模式（如 Surflare、WireGuard），无需再手动开启本地代理端口。", Version: "1.3.11"},
		{Category: "改进", Text: "安全闸门支持一键「测试拦截」与「退出时保持拦截」开关。", Version: "1.3.11"},
		{Category: "改进", Text: "补充识别 Surflare 等常见 VPN 客户端与虚拟网卡。", Version: "1.3.11"},
	},
	"1.3.10": {
		{Category: "新功能", Text: "支持在软件内直接「换节点 / 改道」，兼容 Clash Verge Rev 一键热切节点。", Version: "1.3.10"},
		{Category: "改进", Text: "关闭应用监控时自动提醒残留分流规则，方便一键切回默认代理。", Version: "1.3.10"},
		{Category: "改进", Text: "优化自动更新连接，遇到 GitHub 限流时自动切换直连完成升级。", Version: "1.3.10"},
	},
	"1.3.9": {
		{Category: "新功能", Text: "新增静态住宅 IP 一键生成配置，以及新手 3 步快速上手向导。", Version: "1.3.9"},
		{Category: "修复", Text: "修复部分代理客户端状态识别与健康体检误报问题。", Version: "1.3.9"},
	},
}

func isUserFacingChineseChangelog(body string) bool {
	if strings.Contains(body, "### 新功能") || strings.Contains(body, "### 改进") || strings.Contains(body, "### 修复") {
		return true
	}
	total, cjk := 0, 0
	for _, r := range body {
		if unicode.IsSpace(r) {
			continue
		}
		total++
		if unicode.Is(unicode.Han, r) {
			cjk++
		}
	}
	if total == 0 {
		return false
	}
	return float64(cjk)/float64(total) >= 0.35
}

func ParseMarkdownChangelog(body, ver string) []ChangelogItem {
	lines := strings.Split(body, "\n")
	curCat := ""
	skipOtherPlatform := false
	var items []ChangelogItem
	for _, raw := range lines {
		line := strings.TrimSpace(raw)
		if line == "" {
			continue
		}
		low := strings.ToLower(line)
		if strings.Contains(low, "full changelog") || strings.HasPrefix(low, "https://") || strings.HasPrefix(low, "http://") {
			continue
		}
		if strings.HasPrefix(line, "#") {
			h := strings.ToLower(strings.TrimLeft(line, "# "))
			if h == "macos" || strings.HasPrefix(h, "macos ") {
				skipOtherPlatform = true
				continue
			}
			skipOtherPlatform = false
			switch {
			case strings.Contains(h, "新功能") || strings.Contains(h, "feature") || strings.Contains(h, "added"):
				curCat = "新功能"
			case strings.Contains(h, "修复") || strings.Contains(h, "fix") || strings.Contains(h, "bug"):
				curCat = "修复"
			case strings.Contains(h, "改进") || strings.Contains(h, "优化") || strings.Contains(h, "improv") || strings.Contains(h, "enhanc") || strings.Contains(h, "chang"):
				curCat = "改进"
			case h == "windows" || h == "cross-platform":
				curCat = ""
			}
			continue
		}
		if skipOtherPlatform {
			continue
		}
		if !strings.HasPrefix(line, "- ") && !strings.HasPrefix(line, "* ") {
			continue
		}
		text := strings.TrimSpace(line[2:])
		if text == "" {
			continue
		}
		if strings.HasPrefix(text, "**") {
			if closeIdx := strings.Index(text[2:], "**"); closeIdx >= 0 {
				bold := text[2 : 2+closeIdx]
				rest := strings.TrimSpace(text[2+closeIdx+2:])
				if strings.HasPrefix(rest, ":") || strings.HasPrefix(rest, "：") {
					rest = strings.TrimSpace(strings.TrimLeft(rest, ":："))
					if rest == "" {
						text = bold
					} else {
						text = bold + "：" + rest
					}
				} else if rest != "" {
					text = bold + " " + rest
				} else {
					text = bold
				}
			}
		}
		text = strings.ReplaceAll(text, "**", "")

		cat := curCat
		if cat == "" {
			tLow := strings.ToLower(text)
			switch {
			case strings.Contains(tLow, "修复") || strings.Contains(tLow, "fix") || strings.Contains(tLow, "bug") || strings.Contains(tLow, "解决"):
				cat = "修复"
			case strings.Contains(tLow, "新增") || strings.Contains(tLow, "支持") || strings.HasPrefix(tLow, "add") || strings.Contains(tLow, "new ") || strings.Contains(tLow, "support"):
				cat = "新功能"
			default:
				cat = "改进"
			}
		}
		items = append(items, ChangelogItem{
			Category: cat,
			Text:     text,
			Version:  ver,
		})
	}
	return items
}

func BuildChangelogSummary(currentVersion string, releases []ghRelease, target *ghRelease) *ChangelogSummary {
	curVer := NormalizeVersion(currentVersion)
	sorted := make([]ghRelease, len(releases))
	copy(sorted, releases)
	sort.Slice(sorted, func(i, j int) bool {
		return CompareSemVer(sorted[i].TagName, sorted[j].TagName) > 0
	})

	hasUpdate := target != nil && CompareSemVer(target.TagName, curVer) > 0
	var selected []ghRelease
	if hasUpdate {
		targetVer := NormalizeVersion(target.TagName)
		seenTarget := false
		for _, r := range sorted {
			v := NormalizeVersion(r.TagName)
			if CompareSemVer(v, curVer) > 0 && CompareSemVer(v, targetVer) <= 0 {
				selected = append(selected, r)
				if v == targetVer {
					seenTarget = true
				}
			}
		}
		if !seenTarget {
			selected = append([]ghRelease{*target}, selected...)
		}
	} else if len(sorted) > 0 {
		selected = sorted[:1]
	} else {
		keys := make([]string, 0, len(curatedChineseNotes))
		for k := range curatedChineseNotes {
			keys = append(keys, k)
		}
		sort.Slice(keys, func(i, j int) bool {
			return CompareSemVer(keys[i], keys[j]) > 0
		})
		if len(keys) > 0 {
			selected = append(selected, ghRelease{TagName: "v" + keys[0], Name: "AI NetGuard v" + keys[0]})
		}
	}

	var items []ChangelogItem
	for _, rel := range selected {
		ver := NormalizeVersion(rel.TagName)
		parsed := ParseMarkdownChangelog(rel.Body, ver)
		if isUserFacingChineseChangelog(rel.Body) && len(parsed) > 0 {
			items = append(items, parsed...)
		} else if curated, ok := curatedChineseNotes[ver]; ok {
			items = append(items, curated...)
		} else if len(parsed) > 0 {
			items = append(items, parsed...)
		} else {
			items = append(items, ChangelogItem{
				Category: "改进",
				Text:     fmt.Sprintf("版本 v%s 常规优化与稳定性提升", ver),
				Version:  ver,
			})
		}
	}

	toVer := curVer
	if target != nil {
		toVer = NormalizeVersion(target.TagName)
	} else if len(selected) > 0 {
		toVer = NormalizeVersion(selected[0].TagName)
	}
	vRange := "v" + toVer
	if len(selected) >= 2 {
		vRange = "v" + NormalizeVersion(selected[len(selected)-1].TagName) + " – v" + NormalizeVersion(selected[0].TagName)
	}
	count := len(selected)
	if count < 1 {
		count = 1
	}

	return &ChangelogSummary{
		FromVersion:  curVer,
		ToVersion:    toVer,
		VersionCount: count,
		VersionRange: vRange,
		Items:        items,
	}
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
