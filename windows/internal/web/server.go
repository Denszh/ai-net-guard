package web

import (
	"embed"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/audit"
	"github.com/Denszh/ai-net-guard/windows/internal/cli"
	"github.com/Denszh/ai-net-guard/windows/internal/config"
	"github.com/Denszh/ai-net-guard/windows/internal/engine"
	"github.com/Denszh/ai-net-guard/windows/internal/i18n"
	"github.com/Denszh/ai-net-guard/windows/internal/models"
	"github.com/Denszh/ai-net-guard/windows/internal/platform"
	"github.com/Denszh/ai-net-guard/windows/internal/proxyctl"
	"github.com/Denszh/ai-net-guard/windows/internal/rules"
)

//go:embed static/index.html static/i18n.js
var staticFS embed.FS

type Server struct {
	engine       *engine.MonitorEngine
	listener     net.Listener
	url          string
	showMu       sync.RWMutex
	onShowWindow func()
}

func (s *Server) SetOnShowWindow(fn func()) {
	s.showMu.Lock()
	s.onShowWindow = fn
	s.showMu.Unlock()
}

func Start(eng *engine.MonitorEngine, preferredPort int) (*Server, error) {
	if preferredPort <= 0 {
		preferredPort = 17899
	}
	ln, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", preferredPort))
	if err != nil {
		ln, err = net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			return nil, err
		}
	}

	s := &Server{
		engine:   eng,
		listener: ln,
		url:      fmt.Sprintf("http://%s", ln.Addr().String()),
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/", s.handleIndex)
	mux.HandleFunc("/i18n.js", s.handleI18nJS)
	mux.HandleFunc("/api/state", s.handleState)
	mux.HandleFunc("/api/events", s.handleEvents)
	mux.HandleFunc("/api/probe", s.handleProbe)
	mux.HandleFunc("/api/audit", s.handleAudit)
	mux.HandleFunc("/api/dry-run", s.handleDryRun)
	mux.HandleFunc("/api/kill-switch", s.handleKillSwitch)
	mux.HandleFunc("/api/pause", s.handlePause)
	mux.HandleFunc("/api/resume-app", s.handleResumeApp)
	mux.HandleFunc("/api/lock-exit", s.handleLockExit)
	mux.HandleFunc("/api/claude-setup", s.handleClaudeSetup)
	mux.HandleFunc("/api/rules", s.handleRules)
	mux.HandleFunc("/api/patch-no-resolve", s.handlePatchNoResolve)
	mux.HandleFunc("/api/settings", s.handleSettings)
	mux.HandleFunc("/api/ui-language", s.handleUILanguage)
	mux.HandleFunc("/api/startup", s.handleStartup)
	mux.HandleFunc("/api/fix", s.handleFix)
	mux.HandleFunc("/api/undo", s.handleUndo)
	mux.HandleFunc("/api/apps/discover", s.handleDiscoverApps)
	mux.HandleFunc("/api/safe-launch", s.handleSafeLaunch)
	mux.HandleFunc("/api/open-system", s.handleOpenSystem)
	mux.HandleFunc("/api/proxy/groups", s.handleProxyGroups)
	mux.HandleFunc("/api/proxy/switch", s.handleProxySwitch)
	mux.HandleFunc("/api/app/route-action", s.handleAppRouteAction)
	mux.HandleFunc("/api/guard-proxy/toggle", s.handleGuardProxyToggle)
	mux.HandleFunc("/api/guard-proxy/bind-claude", s.handleGuardProxyBindClaude)
	mux.HandleFunc("/api/guard-proxy/drill", s.handleGuardProxyDrill)
	mux.HandleFunc("/api/mcp-info", s.handleMCPInfo)
	mux.HandleFunc("/api/star", s.handleStarRepo)
	mux.HandleFunc("/api/show-window", s.handleShowWindow)
	mux.HandleFunc("/api/update/status", s.handleUpdateStatus)
	mux.HandleFunc("/api/update/check", s.handleUpdateCheck)
	mux.HandleFunc("/api/update/install", s.handleUpdateInstall)

	srv := &http.Server{
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
	}
	go func() {
		_ = srv.Serve(ln)
	}()
	return s, nil
}

func (s *Server) URL() string {
	return s.url
}

func (s *Server) Close() {
	if s.listener != nil {
		_ = s.listener.Close()
	}
}

func (s *Server) handleI18nJS(w http.ResponseWriter, r *http.Request) {
	data, err := staticFS.ReadFile("static/i18n.js")
	if err != nil {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", "application/javascript; charset=utf-8")
	_, _ = w.Write(data)
}

func (s *Server) handleIndex(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/" {
		http.NotFound(w, r)
		return
	}
	data, err := staticFS.ReadFile("static/index.html")
	if err != nil {
		http.Error(w, "UI missing", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	_, _ = w.Write(data)
}

func (s *Server) handleState(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, s.engine.State())
}

func (s *Server) handleEvents(w http.ResponseWriter, r *http.Request) {
	flusher, ok := w.(http.Flusher)
	if !ok {
		http.Error(w, "streaming unsupported", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")

	sendState := func() {
		b, err := json.Marshal(s.engine.State())
		if err == nil {
			_, _ = fmt.Fprintf(w, "data: %s\n\n", b)
			flusher.Flush()
		}
	}

	subID, ch := s.engine.Subscribe()
	defer s.engine.Unsubscribe(subID)

	sendState()
	heartbeat := time.NewTicker(15 * time.Second)
	defer heartbeat.Stop()

	for {
		select {
		case <-r.Context().Done():
			return
		case _, ok := <-ch:
			if !ok {
				return
			}
			sendState()
		case <-heartbeat.C:
			_, _ = fmt.Fprint(w, ": ping\n\n")
			flusher.Flush()
		}
	}
}

func (s *Server) handleShowWindow(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost && r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	s.showMu.RLock()
	fn := s.onShowWindow
	s.showMu.RUnlock()
	if fn != nil {
		fn()
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleStarRepo(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	if platform.StarGitHubRepo("Denszh", "ai-net-guard") {
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "method": "gh-cli"})
		return
	}
	platform.OpenBrowser("https://github.com/Denszh/ai-net-guard")
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "method": "browser"})
}

func (s *Server) handleUpdateStatus(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, s.engine.UpdateStatus())
}

func (s *Server) handleUpdateCheck(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost && r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	st := s.engine.CheckForUpdates(true)
	writeJSON(w, http.StatusOK, st)
}

func (s *Server) handleUpdateInstall(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	if err := s.engine.InstallUpdate(); err != nil {
		writeJSON(w, http.StatusOK, map[string]any{"ok": false, "error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleProbe(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	go func() {
		s.engine.RefreshSample()
		s.engine.RunExitProbes()
		s.engine.RunHealthAudit()
	}()
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleAudit(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	s.engine.RunExitProbes()
	s.engine.RunHealthAudit()
	writeJSON(w, http.StatusOK, s.engine.State().HealthReport)
}

func (s *Server) handleDryRun(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	rep := s.engine.RunDryRun()
	writeJSON(w, http.StatusOK, rep)
}

func (s *Server) handleKillSwitch(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var body struct {
		Enabled bool `json:"enabled"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	s.engine.SetKillSwitchEnabled(body.Enabled)
	writeJSON(w, http.StatusOK, s.engine.State())
}

func (s *Server) handlePause(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var body struct {
		Minutes int `json:"minutes"`
	}
	_ = json.NewDecoder(r.Body).Decode(&body)
	s.engine.PauseKillSwitch(body.Minutes)
	writeJSON(w, http.StatusOK, s.engine.State())
}

func (s *Server) handleResumeApp(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var body struct {
		AppID string `json:"appId"`
	}
	_ = json.NewDecoder(r.Body).Decode(&body)
	if body.AppID == "" {
		s.engine.ResumeAllFrozenApps()
	} else {
		s.engine.ResumeApp(body.AppID)
	}
	writeJSON(w, http.StatusOK, s.engine.State())
}

func (s *Server) handleLockExit(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	res := cli.RunFixCommand([]string{"lock-exit"}, cli.PlainStyle())
	s.engine.RefreshSample()
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":      res.ExitCode == 0,
		"message": res.Output,
	})
}

func (s *Server) handleClaudeSetup(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var body struct {
		Policy    string `json:"policy"`
		Countries string `json:"countries"`
		Action    string `json:"action"`
		DryRun    bool   `json:"dryRun"`
		Force     bool   `json:"force"`
	}
	_ = json.NewDecoder(r.Body).Decode(&body)
	out := cli.ExecuteClaudeSetup(body.Policy, body.Countries, body.Action, body.DryRun, body.Force, true, cli.PlainStyle())
	if !body.DryRun {
		s.engine.RefreshSample()
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":         out.ExitCode == 0,
		"structured": out.Structured,
		"markdown":   out.Markdown,
	})
}

// handlePatchNoResolve: 给粘贴的 Shadowrocket .conf 补 no-resolve（与 CLI rules --patch-no-resolve 等价）。
func (s *Server) handlePatchNoResolve(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]any{"error": "POST only"})
		return
	}
	var body struct {
		Conf string `json:"conf"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 4<<20)).Decode(&body); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]any{"error": "invalid JSON"})
		return
	}
	patched, changed := rules.PatchNoResolve(body.Conf)
	writeJSON(w, http.StatusOK, map[string]any{"patched": patched, "changed": changed})
}

func (s *Server) handleRules(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var body struct {
		Format          string            `json:"format"`
		Policy          string            `json:"policy"`
		Services        []string          `json:"services"`
		ServicePolicies map[string]string `json:"servicePolicies"`
		Export          bool              `json:"export"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	format, ok := rules.ParseFormat(body.Format)
	if !ok {
		format = models.RuleClash
	}
	svcs := map[models.RuleServiceGroup]bool{}
	for _, s := range body.Services {
		if g, ok := rules.ParseServiceGroup(s); ok {
			svcs[g] = true
		}
	}
	if len(svcs) == 0 {
		svcs[models.ServiceClaude] = true
		svcs[models.ServiceOpenAI] = true
		svcs[models.ServiceCursor] = true
		svcs[models.ServiceGemini] = true
	}
	sp := map[models.RuleServiceGroup]string{}
	for k, v := range body.ServicePolicies {
		if g, ok := rules.ParseServiceGroup(k); ok && strings.TrimSpace(v) != "" {
			sp[g] = strings.TrimSpace(v)
		}
	}
	content := rules.Generate(format, svcs, body.Policy, sp)
	guide := rules.GuideFor(format)
	exportedPath := ""
	var exportErr string
	if body.Export {
		p, err := rules.ExportToDownloads(content, format)
		if err != nil {
			exportErr = err.Error()
		} else {
			exportedPath = p
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"format":       format,
		"content":      content,
		"guide":        guide,
		"exportedPath": exportedPath,
		"exportError":  exportErr,
	})
}

func (s *Server) handleSettings(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodGet {
		writeJSON(w, http.StatusOK, s.engine.State().Settings)
		return
	}
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var updated models.AppSettings
	if err := json.NewDecoder(r.Body).Decode(&updated); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	_, _ = config.Snapshot("web settings update", []string{config.ConfigURL()}, "")
	s.engine.UpdateSettings(updated)
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleUILanguage(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		writeJSON(w, http.StatusOK, map[string]any{"language": i18n.Override()})
	case http.MethodPost:
		var body struct {
			Language string `json:"language"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		choice := i18n.NormalizeChoice(body.Language)
		if err := config.SaveUILanguage(choice); err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]any{"ok": false, "error": err.Error()})
			return
		}
		i18n.SetOverride(choice)
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "language": choice})
	default:
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
	}
}

func (s *Server) handleStartup(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var body struct {
		Enabled bool `json:"enabled"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	err := platform.SetLaunchAtLogin(body.Enabled)
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":      err == nil,
		"enabled": platform.IsLaunchAtLoginEnabled(),
		"error":   errStr(err),
	})
}

func (s *Server) handleFix(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var body struct {
		Args []string `json:"args"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	res := cli.RunFixCommand(body.Args, cli.PlainStyle())
	s.engine.RefreshSample()
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":      res.ExitCode == 0,
		"message": res.Output,
	})
}

func (s *Server) handleUndo(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	msg, err := config.UndoLast("")
	s.engine.RefreshSample()
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":      err == nil,
		"message": msg,
		"error":   errStr(err),
	})
}

func (s *Server) handleDiscoverApps(w http.ResponseWriter, _ *http.Request) {
	installed := platform.ScanInstalledApplications()
	writeJSON(w, http.StatusOK, map[string]any{
		"installed": installed,
		"catalog":   config.KnownAICatalog(),
	})
}

func (s *Server) handleSafeLaunch(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var body struct {
		AppID string `json:"appId"`
	}
	_ = json.NewDecoder(r.Body).Decode(&body)
	st := s.engine.State()
	for _, app := range st.Settings.MonitoredApps {
		if app.ID == body.AppID {
			if app.ID == "claude" && st.GuardProxy.Running && st.GuardProxy.ListenPort > 0 {
				err := platform.SafeLaunchAppWithScheme(app.BundlePath, "http", "127.0.0.1", st.GuardProxy.ListenPort)
				writeJSON(w, http.StatusOK, map[string]any{"ok": err == nil, "error": errStr(err)})
				return
			}
			h, p := app.ResolvedProxy(st.TunnelHealth.DetectedProxyHost, st.TunnelHealth.DetectedProxyPort)
			err := platform.SafeLaunchAppWithScheme(app.BundlePath, "socks5", h, p)
			writeJSON(w, http.StatusOK, map[string]any{"ok": err == nil, "error": errStr(err)})
			return
		}
	}
	writeJSON(w, http.StatusNotFound, map[string]any{"ok": false, "error": "应用未找到"})
}

func (s *Server) handleOpenSystem(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var body struct {
		Target string `json:"target"`
		URL    string `json:"url"`
	}
	_ = json.NewDecoder(r.Body).Decode(&body)
	switch body.Target {
	case "proxy":
		platform.OpenSystemProxySettings()
	case "network":
		platform.OpenSystemNetworkSettings()
	case "dateTime":
		platform.OpenSystemDateTimeSettings()
	case "firewall":
		platform.OpenFirewallSettings()
	case "github":
		platform.OpenBrowser("https://github.com/Denszh/ai-net-guard")
	case "release":
		relURL := strings.TrimSpace(s.engine.UpdateStatus().ReleaseURL)
		if !strings.HasPrefix(relURL, "https://github.com/Denszh/ai-net-guard") {
			relURL = "https://github.com/Denszh/ai-net-guard/releases"
		}
		platform.OpenBrowser(relURL)
	case "docs":
		platform.OpenBrowser("https://denszh.github.io/ai-net-guard/")
	case "issue":
		u := strings.TrimSpace(body.URL)
		if !strings.HasPrefix(u, "https://github.com/Denszh/ai-net-guard/issues/new") {
			writeJSON(w, http.StatusBadRequest, map[string]any{"ok": false, "error": "invalid issue url"})
			return
		}
		platform.OpenBrowser(u)
	case "proxyApp":
		name, p, ok := audit.PreferredProxyApp(s.engine.State().TunnelHealth)
		if !ok {
			writeJSON(w, http.StatusOK, map[string]any{
				"ok":    false,
				"error": "未自动找到代理软件路径，请从右下角系统托盘手动打开 Clash / v2rayN",
			})
			return
		}
		err := platform.LaunchPath(p)
		writeJSON(w, http.StatusOK, map[string]any{
			"ok":    err == nil,
			"name":  name,
			"path":  p,
			"error": errStr(err),
		})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleProxyGroups(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	snap := proxyctl.ListGroups()
	appID := strings.TrimSpace(r.URL.Query().Get("appId"))
	var suggested string
	if appID != "" && snap.Available {
		st := s.engine.State()
		for _, a := range st.Settings.MonitoredApps {
			if a.ID == appID {
				suggested = proxyctl.InferBestGroupForApp(a.Name, a.CustomPolicyName, snap.Groups)
				break
			}
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"available":      snap.Available,
		"source":         snap.Source,
		"groups":         snap.Groups,
		"error":          snap.Error,
		"suggestedGroup": suggested,
	})
}

func (s *Server) mutateMonitoredApp(appID, reason string, fn func(app *models.MonitoredAppConfig)) (models.MonitoredAppConfig, bool) {
	st := s.engine.State()
	settings := st.Settings
	for i := range settings.MonitoredApps {
		if settings.MonitoredApps[i].ID == appID {
			_, _ = config.Snapshot(reason, []string{config.ConfigURL()}, "")
			fn(&settings.MonitoredApps[i])
			updated := settings.MonitoredApps[i]
			s.engine.UpdateSettings(settings)
			s.engine.ResumeApp(appID)
			return updated, true
		}
	}
	return models.MonitoredAppConfig{}, false
}

func (s *Server) handleProxySwitch(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var body struct {
		Group         string `json:"group"`
		Node          string `json:"node"`
		AppID         string `json:"appId"`
		RelaxGeoFence bool   `json:"relaxGeoFence"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	if err := proxyctl.SwitchGroupNode(body.Group, body.Node); err != nil {
		writeJSON(w, http.StatusOK, map[string]any{
			"ok":    false,
			"error": err.Error(),
		})
		return
	}
	if body.AppID != "" && body.RelaxGeoFence {
		s.mutateMonitoredApp(body.AppID, "proxy hot switch "+body.Group+" -> "+body.Node, func(app *models.MonitoredAppConfig) {
			app.ExpectedCountries = ""
			app.ExpectedIPPrefix = ""
			app.FreezeOnExitIPChange = false
			if strings.TrimSpace(app.CustomPolicyName) == "" {
				app.CustomPolicyName = body.Group
			}
		})
	}
	go s.engine.RunExitProbes()
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":    true,
		"group": body.Group,
		"node":  body.Node,
	})
}

func (s *Server) handleAppRouteAction(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var body struct {
		AppID     string `json:"appId"`
		Action    string `json:"action"` // relax | resetDefault | setPolicy
		Policy    string `json:"policy"`
		Countries string `json:"countries"`
		UnlockIP  bool   `json:"unlockIP"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	if strings.TrimSpace(body.AppID) == "" {
		writeJSON(w, http.StatusBadRequest, map[string]any{"ok": false, "error": "缺少 appId"})
		return
	}

	var msg string
	updated, found := s.mutateMonitoredApp(body.AppID, "app route action "+body.Action, func(app *models.MonitoredAppConfig) {
		switch body.Action {
		case "relax":
			app.ExpectedCountries = ""
			app.ExpectedIPPrefix = ""
			app.FreezeOnExitIPChange = false
			msg = fmt.Sprintf("已放开 %s 的地区与 IP 锁，监控继续保持", app.Name)
		case "resetDefault":
			app.CustomPolicyName = ""
			app.CustomProxyHost = ""
			app.CustomProxyPort = 0
			app.ExpectedCountries = ""
			app.ExpectedIPPrefix = ""
			app.FreezeOnExitIPChange = false
			msg = fmt.Sprintf("已重置 %s 为走默认总代理（PROXY），请在代理客户端替换下方规则", app.Name)
		case "setPolicy":
			app.CustomPolicyName = strings.TrimSpace(body.Policy)
			app.ExpectedCountries = strings.ToUpper(strings.TrimSpace(body.Countries))
			if body.UnlockIP {
				app.FreezeOnExitIPChange = false
			}
			msg = fmt.Sprintf("已保存 %s 的分流配置", app.Name)
		case "allowTunFallback":
			app.RequireExplicitProxy = false
			msg = fmt.Sprintf("已允许 %s 保留 TUN 兜底（关闭严检）", app.Name)
		}
	})
	if !found {
		writeJSON(w, http.StatusNotFound, map[string]any{"ok": false, "error": "未找到目标应用"})
		return
	}

	resp := map[string]any{
		"ok":      true,
		"app":     updated,
		"message": msg,
	}
	if body.Action == "resetDefault" {
		st := s.engine.State()
		srcLow := strings.ToLower(st.TunnelHealth.DetectedProxySource)
		fmtKind := models.RuleClash
		if strings.Contains(srcLow, "v2ray") || strings.Contains(srcLow, "hiddify") || strings.Contains(srcLow, "neko") || strings.Contains(srcLow, "sing") {
			fmtKind = models.RuleSingBox
		}
		svcs := map[models.RuleServiceGroup]bool{
			models.ServiceClaude: true,
			models.ServiceOpenAI: true,
			models.ServiceCursor: true,
			models.ServiceGemini: true,
		}
		sp := map[models.RuleServiceGroup]string{}
		for _, a := range st.Settings.MonitoredApps {
			if !a.Enabled || strings.TrimSpace(a.CustomPolicyName) == "" {
				continue
			}
			if g, ok := rules.ParseServiceGroup(a.ID); ok {
				sp[g] = strings.TrimSpace(a.CustomPolicyName)
			}
		}
		resp["format"] = fmtKind
		resp["rulesContent"] = rules.Generate(fmtKind, svcs, "PROXY", sp)
	}
	go s.engine.RunExitProbes()
	writeJSON(w, http.StatusOK, resp)
}

func (s *Server) handleGuardProxyToggle(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	cur := s.engine.State().Settings
	body := struct {
		Enabled       *bool    `json:"enabled"`
		Port          *int     `json:"port"`
		CacheTTL      *float64 `json:"cacheTTLSeconds"`
		StrictNoCache *bool    `json:"strictNoCache"`
		FailClosed    *bool    `json:"failClosedOnQuit"`
	}{}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	enabled := cur.GuardProxyEnabled
	if body.Enabled != nil {
		enabled = *body.Enabled
	}
	port := cur.GuardProxyPort
	if body.Port != nil && *body.Port >= 1024 && *body.Port <= 65535 {
		port = *body.Port
	}
	ttl := cur.GuardProxyCacheTTLSeconds
	if body.CacheTTL != nil && *body.CacheTTL > 0 {
		ttl = *body.CacheTTL
	}
	strictNoCache := cur.GuardProxyStrictNoCache
	if body.StrictNoCache != nil {
		strictNoCache = *body.StrictNoCache
	}
	failClosed := cur.GuardProxyFailClosedOnQuit
	if body.FailClosed != nil {
		failClosed = *body.FailClosed
	}

	if err := s.engine.SetGuardProxyConfig(enabled, port, ttl, strictNoCache, failClosed); err != nil {
		writeJSON(w, http.StatusOK, map[string]any{
			"ok":         false,
			"error":      err.Error(),
			"guardProxy": s.engine.State().GuardProxy,
		})
		return
	}
	st := s.engine.State()
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":         true,
		"guardProxy": st.GuardProxy,
		"settings":   st.Settings,
	})
}

func (s *Server) handleGuardProxyBindClaude(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var body struct {
		Bind bool `json:"bind"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	msg, err := s.engine.BindClaudeToGuardProxy(body.Bind)
	if err != nil {
		writeJSON(w, http.StatusOK, map[string]any{"ok": false, "error": err.Error()})
		return
	}
	st := s.engine.State()
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":           true,
		"message":      msg,
		"guardProxy":   st.GuardProxy,
		"tunnelHealth": st.TunnelHealth,
	})
}

func (s *Server) handleGuardProxyDrill(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	res := s.engine.RunGuardProxyDrill()
	writeJSON(w, http.StatusOK, res)
}

func (s *Server) handleMCPInfo(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{
		"executable":  cli.ResolvedExecutablePath(),
		"claudeCmd":   cli.ClaudeMCPAddCommand(),
		"jsonSnippet": cli.MCPJSONSnippet(),
	})
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func errStr(err error) string {
	if err == nil {
		return ""
	}
	return err.Error()
}
