package engine

import (
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"strings"
	"sync"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/audit"
	"github.com/Denszh/ai-net-guard/windows/internal/classifier"
	"github.com/Denszh/ai-net-guard/windows/internal/config"
	"github.com/Denszh/ai-net-guard/windows/internal/guardproxy"
	"github.com/Denszh/ai-net-guard/windows/internal/models"
	"github.com/Denszh/ai-net-guard/windows/internal/platform"
	"github.com/Denszh/ai-net-guard/windows/internal/probe"
	"github.com/Denszh/ai-net-guard/windows/internal/proxyctl"
	"github.com/Denszh/ai-net-guard/windows/internal/updater"
)

type EngineState struct {
	Version                  string                             `json:"version"`
	Settings                 models.AppSettings                 `json:"settings"`
	UpdateStatus             updater.Status                     `json:"updateStatus"`
	GuardProxy               models.GuardProxyStatus            `json:"guardProxy"`
	Snapshots                []models.AppNetworkSnapshot        `json:"snapshots"`
	TunnelHealth             models.TunnelHealth                `json:"tunnelHealth"`
	ClaudeProbe              *models.ExitProbeResult            `json:"claudeProbe,omitempty"`
	GeneralProbe             *models.ExitProbeResult            `json:"generalProbe,omitempty"`
	ExitProbesByApp          map[string]models.ExitProbeResult  `json:"exitProbesByApp"`
	Alerts                   []models.LeakAlert                 `json:"alerts"`
	Sessions                 []models.NetworkSessionRecord      `json:"sessions"`
	GlobalHistory            []models.TrafficPoint              `json:"globalHistory"`
	FrozenApps               map[string]models.FrozenAppInfo    `json:"frozenApps"`
	DailyStats               map[string]models.DailyStatsRecord `json:"dailyStats"`
	HealthReport             *models.HealthAuditReport          `json:"healthReport,omitempty"`
	DryRunReport             *models.DryRunReport               `json:"dryRunReport,omitempty"`
	AISessionSummary         models.AISessionSummary            `json:"aiSessionSummary"`
	WebRTCProbe              *models.WebRTCProbeResult          `json:"webRTCProbe,omitempty"`
	DNSLeakProbe             *models.DNSLeakProbeResult         `json:"dnsLeakProbe,omitempty"`
	ExitIPQuality            *models.ExitIPQuality              `json:"exitIPQuality,omitempty"`
	LastUpdated              time.Time                          `json:"lastUpdated"`
	IsProbing                bool                               `json:"isProbing"`
	KillSwitchPausedUntil    *time.Time                         `json:"killSwitchPausedUntil,omitempty"`
	KillSwitchPauseRemainSec int                                `json:"killSwitchPauseRemainingSec"`
	KillSwitchEffectivelyOn  bool                               `json:"killSwitchEffectivelyActive"`
	IsGuardEscorting         bool                               `json:"isGuardEscorting"`
	NetworkGuardNotice       string                             `json:"networkGuardNotice,omitempty"`
	LaunchAtLoginEnabled     bool                               `json:"launchAtLoginEnabled"`
}

type MonitorEngine struct {
	mu sync.RWMutex

	settings         models.AppSettings
	snapshots        []models.AppNetworkSnapshot
	tunnelHealth     models.TunnelHealth
	claudeProbe      *models.ExitProbeResult
	generalProbe     *models.ExitProbeResult
	exitProbesByApp  map[string]models.ExitProbeResult
	alerts           []models.LeakAlert
	sessionMap       map[string]models.NetworkSessionRecord
	sessions         []models.NetworkSessionRecord
	globalHistory    []models.TrafficPoint
	historyByApp     map[string][]models.TrafficPoint
	frozenApps       map[string]models.FrozenAppInfo
	dailyStats       map[string]models.DailyStatsRecord
	healthReport     *models.HealthAuditReport
	dryRunReport     *models.DryRunReport
	aiSessionSummary models.AISessionSummary
	webRTCProbe      *models.WebRTCProbeResult
	dnsLeakProbe     *models.DNSLeakProbeResult
	exitIPQuality    *models.ExitIPQuality
	lastUpdated      time.Time
	isProbing        bool
	pausedUntil      *time.Time
	isGuardEscorting bool
	guardNotice      string

	prevIfBytes        *platform.InterfaceBytes
	prevSampleTime     *time.Time
	lastStatsFlush     time.Time
	lastAISessionScan  time.Time
	lastAlertCooldown  map[string]time.Time
	wasProxyOpen       bool
	lastConfigModTime  time.Time
	settingsGen        uint64
	lastStableIPByApp  map[string]string
	lastObservedGlobal string
	lastControllerNow  map[string]string

	guardProxy   *guardproxy.Server
	guardRunPort int

	stopCh       chan struct{}
	stopOnce     sync.Once
	listenersMu  sync.Mutex
	listeners    map[int]chan struct{}
	nextListenID int

	updater       *updater.Manager
	onRequestQuit func()

	OnLeakAlert       func(alert models.LeakAlert)
	OnUpdateAvailable func(status updater.Status)
}

func NewMonitorEngine() *MonitorEngine {
	s := config.Load()
	eng := &MonitorEngine{
		settings:          s,
		lastConfigModTime: config.ConfigModTime(),
		exitProbesByApp:   map[string]models.ExitProbeResult{},
		sessionMap:        map[string]models.NetworkSessionRecord{},
		historyByApp:      map[string][]models.TrafficPoint{},
		frozenApps:        map[string]models.FrozenAppInfo{},
		dailyStats:        config.LoadStats(),
		lastStatsFlush:    time.Now(),
		lastAlertCooldown: map[string]time.Time{},
		lastStableIPByApp: map[string]string{},
		lastControllerNow: map[string]string{},
		stopCh:            make(chan struct{}),
		listeners:         map[int]chan struct{}{},
	}
	eng.guardProxy = guardproxy.New(nil, eng.handleGuardProxyBlocked)
	eng.updater = updater.NewManager(updater.Options{
		CurrentVersion: models.AppVersion,
		GetProxy: func() (string, int, bool) {
			eng.mu.RLock()
			defer eng.mu.RUnlock()
			return eng.tunnelHealth.DetectedProxyHost, eng.tunnelHealth.DetectedProxyPort, eng.tunnelHealth.ProxyPortOpen
		},
		GetSettings: func() (bool, bool) {
			eng.mu.RLock()
			defer eng.mu.RUnlock()
			return eng.settings.AutoCheckUpdates, eng.settings.ReceiveBetaUpdates
		},
		OnChange: func(_ updater.Status) {
			eng.notifySubscribers()
		},
		OnUpdateFound: func(st updater.Status) {
			if eng.OnUpdateAvailable != nil {
				eng.OnUpdateAvailable(st)
			}
		},
		OnRequestQuit: func() {
			eng.mu.RLock()
			fn := eng.onRequestQuit
			eng.mu.RUnlock()
			if fn != nil {
				fn()
			}
		},
	})
	return eng
}

func (e *MonitorEngine) Start() {
	e.syncGuardProxy()
	go e.fastLoop()
	go e.slowLoop()
	go e.guardNodeWatcherLoop()
	if e.updater != nil {
		go e.updater.StartBackground(e.stopCh)
	}
}

func (e *MonitorEngine) SetOnRequestQuit(fn func()) {
	e.mu.Lock()
	e.onRequestQuit = fn
	e.mu.Unlock()
}

func (e *MonitorEngine) UpdateStatus() updater.Status {
	if e.updater == nil {
		return updater.Status{State: updater.StateIdle, CurrentVersion: updater.NormalizeVersion(models.AppVersion)}
	}
	return e.updater.Status()
}

func (e *MonitorEngine) CheckForUpdates(manual bool) updater.Status {
	if e.updater == nil {
		return updater.Status{State: updater.StateIdle, CurrentVersion: updater.NormalizeVersion(models.AppVersion)}
	}
	return e.updater.CheckNow(manual)
}

func (e *MonitorEngine) InstallUpdate() error {
	if e.updater == nil {
		return fmt.Errorf("更新管理器未就绪")
	}
	return e.updater.StartDownloadAndInstall()
}

func (e *MonitorEngine) Stop() {
	e.stopOnce.Do(func() {
		close(e.stopCh)
	})
	if e.guardProxy != nil {
		e.guardProxy.Stop()
	}
	e.mu.RLock()
	statsCopy := copyStatsMap(e.dailyStats)
	s := e.settings
	health := e.tunnelHealth
	e.mu.RUnlock()
	if !s.GuardProxyFailClosedOnQuit && s.GuardProxyPort > 0 && health.DetectedProxyPort > 0 {
		if boundGuard, _ := config.CheckClaudeCLISettings(s.GuardProxyPort); boundGuard {
			upHost := health.DetectedProxyHost
			if upHost == "" {
				upHost = "127.0.0.1"
			}
			_, _ = config.ToggleClaudeCLIProxyLock(true, upHost, health.DetectedProxyPort)
		}
	}
	_ = config.SaveStats(statsCopy)
}

func (e *MonitorEngine) Subscribe() (int, <-chan struct{}) {
	e.listenersMu.Lock()
	defer e.listenersMu.Unlock()
	e.nextListenID++
	id := e.nextListenID
	ch := make(chan struct{}, 1)
	e.listeners[id] = ch
	return id, ch
}

func (e *MonitorEngine) Unsubscribe(id int) {
	e.listenersMu.Lock()
	defer e.listenersMu.Unlock()
	if ch, ok := e.listeners[id]; ok {
		delete(e.listeners, id)
		close(ch)
	}
}

func (e *MonitorEngine) notifySubscribers() {
	e.listenersMu.Lock()
	defer e.listenersMu.Unlock()
	for _, ch := range e.listeners {
		select {
		case ch <- struct{}{}:
		default:
		}
	}
}

func (e *MonitorEngine) State() EngineState {
	e.mu.RLock()
	defer e.mu.RUnlock()

	remSec := 0
	effActive := e.settings.KillSwitchEnabled
	var pausedPtr *time.Time
	if e.pausedUntil != nil {
		rem := int(time.Until(*e.pausedUntil).Seconds())
		if rem > 0 {
			remSec = rem
			effActive = false
			t := *e.pausedUntil
			pausedPtr = &t
		}
	}

	var updStatus updater.Status
	if e.updater != nil {
		updStatus = e.updater.Status()
	}
	var gpStatus models.GuardProxyStatus
	if e.guardProxy != nil {
		gpStatus = e.guardProxy.Status()
	}

	return EngineState{
		Version:                  updater.NormalizeVersion(models.AppVersion),
		Settings:                 e.settings,
		UpdateStatus:             updStatus,
		GuardProxy:               gpStatus,
		Snapshots:                append([]models.AppNetworkSnapshot{}, e.snapshots...),
		TunnelHealth:             e.tunnelHealth,
		ClaudeProbe:              e.claudeProbe,
		GeneralProbe:             e.generalProbe,
		ExitProbesByApp:          copyProbesMap(e.exitProbesByApp),
		Alerts:                   append([]models.LeakAlert{}, e.alerts...),
		Sessions:                 append([]models.NetworkSessionRecord{}, e.sessions...),
		GlobalHistory:            append([]models.TrafficPoint{}, e.globalHistory...),
		FrozenApps:               copyFrozenMap(e.frozenApps),
		DailyStats:               copyStatsMap(e.dailyStats),
		HealthReport:             e.healthReport,
		DryRunReport:             e.dryRunReport,
		AISessionSummary:         e.aiSessionSummary,
		WebRTCProbe:              e.webRTCProbe,
		DNSLeakProbe:             e.dnsLeakProbe,
		ExitIPQuality:            e.exitIPQuality,
		LastUpdated:              e.lastUpdated,
		IsProbing:                e.isProbing,
		KillSwitchPausedUntil:    pausedPtr,
		KillSwitchPauseRemainSec: remSec,
		KillSwitchEffectivelyOn:  effActive,
		IsGuardEscorting:         e.isGuardEscorting,
		NetworkGuardNotice:       e.guardNotice,
		LaunchAtLoginEnabled:     platform.IsLaunchAtLoginEnabled(),
	}
}

func (e *MonitorEngine) fastLoop() {
	for {
		e.RefreshSample()
		e.mu.RLock()
		sec := e.settings.RefreshIntervalSeconds
		e.mu.RUnlock()
		if sec < 1.0 {
			sec = 1.0
		}
		select {
		case <-e.stopCh:
			return
		case <-time.After(time.Duration(sec * float64(time.Second))):
		}
	}
}

func (e *MonitorEngine) slowLoop() {
	for {
		e.RunSlowDiagnostics()
		e.mu.RLock()
		sec := e.settings.ExitProbeIntervalSeconds
		e.mu.RUnlock()
		if sec < 5.0 {
			sec = 5.0
		}
		select {
		case <-e.stopCh:
			return
		case <-time.After(time.Duration(sec * float64(time.Second))):
		}
	}
}

func (e *MonitorEngine) UpdateSettings(newSettings models.AppSettings) {
	_ = config.Save(newSettings)
	mod := config.ConfigModTime()

	e.mu.Lock()
	oldSettings := e.settings
	e.settings = newSettings
	e.lastConfigModTime = mod
	e.settingsGen++

	enabledIDs := make(map[string]bool, len(newSettings.MonitoredApps))
	for _, app := range newSettings.MonitoredApps {
		if app.Enabled {
			enabledIDs[app.ID] = true
		}
	}
	filtered := e.snapshots[:0]
	for _, snap := range e.snapshots {
		if enabledIDs[snap.Config.ID] {
			filtered = append(filtered, snap)
		}
	}
	e.snapshots = filtered
	for id := range e.exitProbesByApp {
		if !enabledIDs[id] {
			delete(e.exitProbesByApp, id)
		}
	}
	for id := range e.frozenApps {
		if !enabledIDs[id] {
			e.resumeFrozenAppLocked(id)
		}
	}
	if (newSettings.ExpectedExitIP != oldSettings.ExpectedExitIP || newSettings.ExpectedExitCountry != oldSettings.ExpectedExitCountry) && e.claudeProbe != nil {
		expIP := strings.TrimSpace(newSettings.ExpectedExitIP)
		expCountry := strings.ToUpper(strings.TrimSpace(newSettings.ExpectedExitCountry))
		if expIP == "" && expCountry == "" {
			e.claudeProbe.MatchesExpected = nil
		} else {
			ipMatch := expIP == "" || e.claudeProbe.IP == expIP
			countryMatch := expCountry == "" || strings.EqualFold(e.claudeProbe.Country, expCountry)
			matched := ipMatch && countryMatch
			e.claudeProbe.MatchesExpected = &matched
		}
	}
	e.mu.Unlock()
	_ = e.syncGuardProxy()
	e.notifySubscribers()

	go func() {
		e.RefreshSample()
		e.RunExitProbes()
		e.RunHealthAudit()
	}()
}

func (e *MonitorEngine) SetKillSwitchEnabled(enabled bool) {
	e.mu.Lock()
	s := e.settings
	s.KillSwitchEnabled = enabled
	if enabled {
		e.pausedUntil = nil
	}
	e.settings = s
	e.mu.Unlock()
	_ = config.Save(s)
	e.mu.Lock()
	e.lastConfigModTime = config.ConfigModTime()
	e.mu.Unlock()
	_ = e.syncGuardProxy()
	e.RunHealthAudit()
	e.notifySubscribers()
}

func (e *MonitorEngine) PauseKillSwitch(minutes int) {
	if minutes <= 0 {
		e.ResumeKillSwitchFromPause()
		return
	}
	until := time.Now().Add(time.Duration(minutes) * time.Minute)
	e.mu.Lock()
	e.pausedUntil = &until
	e.guardNotice = fmt.Sprintf("断网保护已临时暂停 %d 分钟，到期自动恢复", minutes)
	e.mu.Unlock()

	e.ResumeAllFrozenApps()
	_ = e.syncGuardProxy()
	e.notifySubscribers()

	go func(target time.Time) {
		timer := time.NewTimer(time.Until(target))
		defer timer.Stop()
		select {
		case <-e.stopCh:
			return
		case <-timer.C:
			e.mu.Lock()
			if e.pausedUntil != nil && e.pausedUntil.Equal(target) {
				e.pausedUntil = nil
				e.guardNotice = "暂停倒计时结束，已自动恢复断网保护并复检"
			}
			e.mu.Unlock()
			e.RefreshSample()
			e.RunExitProbes()
		}
	}(until)
}

func (e *MonitorEngine) ResumeKillSwitchFromPause() {
	e.mu.Lock()
	e.pausedUntil = nil
	e.guardNotice = ""
	e.mu.Unlock()
	_ = e.syncGuardProxy()
	e.RefreshSample()
	e.notifySubscribers()
}

func (e *MonitorEngine) TriggerWakeOrNetworkGuard(reason string) {
	platform.InvalidateNetworkCaches()
	e.mu.Lock()
	e.isGuardEscorting = true
	e.guardNotice = fmt.Sprintf("检测到%s，正在复检代理与出口...", reason)
	e.mu.Unlock()
	e.notifySubscribers()

	go func() {
		defer func() {
			time.Sleep(3 * time.Second)
			e.mu.Lock()
			e.isGuardEscorting = false
			e.guardNotice = ""
			e.mu.Unlock()
			e.notifySubscribers()
		}()
		e.RefreshSample()
		e.RunExitProbes()
		e.RunHealthAudit()
	}()
}

func (e *MonitorEngine) RefreshSample() {
	// Hot-reload config.json if modified by CLI / MCP
	didHotReload := false
	if diskMod := config.ConfigModTime(); !diskMod.IsZero() {
		e.mu.Lock()
		if diskMod.After(e.lastConfigModTime) {
			reloaded := config.Load()
			e.lastConfigModTime = diskMod
			e.settings = reloaded
			didHotReload = true
		}
		currentSettings := e.settings
		e.mu.Unlock()
		_ = currentSettings
	}

	e.mu.RLock()
	currentSettings := e.settings
	sampleGen := e.settingsGen
	e.mu.RUnlock()

	sampleTime := time.Now()
	health := probe.CollectTunnelHealth(currentSettings)
	procs := platform.CollectProcesses()
	pidToAppID, pidToName := platform.BuildProcessMap(procs, currentSettings.MonitoredApps)
	ifBytes := platform.CollectInterfaceBytes()

	customProxyByApp := map[string]struct {
		Host string
		Port int
	}{}
	customPortStatus := map[string]bool{}
	for _, app := range currentSettings.MonitoredApps {
		if app.Enabled && app.HasCustomProxy() {
			h, p := app.ResolvedProxy(health.DetectedProxyHost, health.DetectedProxyPort)
			customProxyByApp[app.ID] = struct {
				Host string
				Port int
			}{Host: h, Port: p}
			key := fmt.Sprintf("%s:%d", h, p)
			if _, exists := customPortStatus[key]; !exists {
				customPortStatus[key] = probe.CheckTCPPort(h, p, 200)
			}
		}
	}

	connsByApp := probe.CollectConnections(
		pidToAppID,
		pidToName,
		health.DetectedProxyHost,
		health.DetectedProxyPort,
		health,
		customProxyByApp,
	)

	pidsByApp := map[string][]int32{}
	for pid, appID := range pidToAppID {
		pidsByApp[appID] = append(pidsByApp[appID], pid)
	}

	e.mu.Lock()
	if sampleGen != e.settingsGen {
		e.mu.Unlock()
		return
	}
	hasChannel := health.ProxyPortOpen || health.ShadowrocketTunnelUp
	proxyTransitionedUp := !e.wasProxyOpen && hasChannel
	e.wasProxyOpen = hasChannel
	e.tunnelHealth = health

	if e.pausedUntil != nil && time.Now().After(*e.pausedUntil) {
		e.pausedUntil = nil
	}
	isKillSwitchEffectivelyActive := currentSettings.KillSwitchEnabled && e.pausedUntil == nil

	dt := currentSettings.RefreshIntervalSeconds
	if e.prevSampleTime != nil {
		dt = sampleTime.Sub(*e.prevSampleTime).Seconds()
		if dt < 0.5 {
			dt = 0.5
		}
	}

	var aggDeltaIn, aggDeltaOut uint64
	if e.prevIfBytes != nil {
		if ifBytes.BytesIn >= e.prevIfBytes.BytesIn {
			aggDeltaIn = ifBytes.BytesIn - e.prevIfBytes.BytesIn
		}
		if ifBytes.BytesOut >= e.prevIfBytes.BytesOut {
			aggDeltaOut = ifBytes.BytesOut - e.prevIfBytes.BytesOut
		}
	}
	e.prevIfBytes = &ifBytes
	e.prevSampleTime = &sampleTime

	aggSpeedIn := float64(aggDeltaIn) / dt
	aggSpeedOut := float64(aggDeltaOut) / dt

	for k, rec := range e.sessionMap {
		rec.IsActive = false
		e.sessionMap[k] = rec
	}

	var newSnapshots []models.AppNetworkSnapshot
	var detectedAlerts []models.LeakAlert
	var activeSessionIDs []string
	appNamesMap := map[string]string{}
	anyAppHasLeak := false
	newLeakEvents := 0

	for _, appCfg := range currentSettings.MonitoredApps {
		if !appCfg.Enabled {
			continue
		}
		appNamesMap[appCfg.ID] = appCfg.Name
		pids := pidsByApp[appCfg.ID]
		allRecords := connsByApp[appCfg.ID]

		var nonIPC, ipc []models.ConnectionRecord
		for _, r := range allRecords {
			if r.RouteKind == models.RouteLocalIPC {
				ipc = append(ipc, r)
			} else {
				nonIPC = append(nonIPC, r)
			}
		}

		for _, conn := range nonIPC {
			sKey := fmt.Sprintf("%s-%s", appCfg.ID, conn.RemoteEndpoint())
			activeSessionIDs = append(activeSessionIDs, sKey)
			if existing, ok := e.sessionMap[sKey]; ok {
				existing.LastSeen = sampleTime
				existing.HitCount++
				existing.IsActive = true
				existing.RouteKind = conn.RouteKind
				existing.ProcessName = conn.ProcessName
				e.sessionMap[sKey] = existing
			} else {
				e.sessionMap[sKey] = models.NetworkSessionRecord{
					ID:             sKey,
					AppID:          appCfg.ID,
					AppName:        appCfg.Name,
					ProcessName:    conn.ProcessName,
					Proto:          conn.Proto,
					RemoteEndpoint: conn.RemoteEndpoint(),
					RouteKind:      conn.RouteKind,
					FirstSeen:      sampleTime,
					LastSeen:       sampleTime,
					HitCount:       1,
					IsActive:       true,
				}
			}
		}

		var primaryRoute models.RouteKind
		bestRank := -1
		candidates := nonIPC
		if len(candidates) == 0 {
			candidates = ipc
		}
		for _, c := range candidates {
			if c.RouteKind.PriorityRank() > bestRank {
				bestRank = c.RouteKind.PriorityRank()
				primaryRoute = c.RouteKind
			}
		}

		rb := models.SummarizeAppRoutes(appCfg, health.ProxyPortOpen, nonIPC)
		directLeaks := rb.DirectLeaks
		hasWebRTCLeak := rb.HasWebRTCLeak
		hasDirectLeak := rb.HasDirectLeak
		if hasDirectLeak {
			anyAppHasLeak = true
		}
		hasTunOnly := rb.HasTunOnly
		hasPartialTun := rb.HasPartialTun
		explicitCount := rb.ExplicitCount
		tunCount := rb.TunCount
		explicitProcs := rb.ExplicitProcs
		tunProcs := rb.TunProcs
		leakProcs := rb.LeakProcs

		resolvedHost, resolvedPort := appCfg.ResolvedProxy(health.DetectedProxyHost, health.DetectedProxyPort)
		appPortOpen := health.ProxyPortOpen || health.ShadowrocketTunnelUp
		if appCfg.HasCustomProxy() {
			appPortOpen = customPortStatus[fmt.Sprintf("%s:%d", resolvedHost, resolvedPort)]
		}

		var appProbe *models.ExitProbeResult
		if p, ok := e.exitProbesByApp[appCfg.ID]; ok {
			cp := p
			appProbe = &cp
		} else if appCfg.ID == "claude" && e.claudeProbe != nil {
			cp := *e.claudeProbe
			appProbe = &cp
		} else if e.generalProbe != nil {
			cp := *e.generalProbe
			appProbe = &cp
		}

		var geoViolation, exitIPDrift string
		if appPortOpen && appProbe != nil {
			geoViolation = classifier.EvaluateGeoFence(appCfg.ExpectedCountries, appCfg.ExpectedIPPrefix, appProbe.IP, appProbe.Country)
			expIP := currentSettings.ExpectedExitIP
			if appCfg.HasCustomProxy() {
				expIP = ""
			}
			exitIPDrift = classifier.EvaluateExitIPDrift(expIP, e.lastStableIPByApp[appCfg.ID], appProbe.IP, appProbe.Country, appCfg.FreezeOnExitIPChange)
		}

		for _, leak := range directLeaks {
			key := fmt.Sprintf("%s-%s", appCfg.ID, leak.RemoteIP)
			if e.shouldEmitAlertLocked(key, sampleTime) {
				newLeakEvents++
				sev := "leak"
				msg := fmt.Sprintf("%s (%s) 发生直连泄漏：%s → %s", appCfg.Name, leak.ProcessName, leak.LocalEndpoint(), leak.RemoteEndpoint())
				if leak.IsWebRTCLeak {
					sev = "webrtc_leak"
					msg = fmt.Sprintf("%s (%s) 发生 WebRTC/UDP 直连泄漏：%s → %s", appCfg.Name, leak.ProcessName, leak.LocalEndpoint(), leak.RemoteEndpoint())
				}
				detectedAlerts = append(detectedAlerts, models.LeakAlert{
					ID:             newAlertID(),
					Timestamp:      sampleTime,
					AppName:        appCfg.Name,
					ProcessName:    leak.ProcessName,
					PID:            leak.PID,
					LocalEndpoint:  leak.LocalEndpoint(),
					RemoteEndpoint: leak.RemoteEndpoint(),
					Severity:       sev,
					Message:        msg,
				})
			}
		}

		if geoViolation != "" {
			ipStr, cStr := "-", "?"
			if appProbe != nil {
				if appProbe.IP != "" {
					ipStr = appProbe.IP
				}
				if appProbe.Country != "" {
					cStr = appProbe.Country
				}
			}
			key := fmt.Sprintf("geo-%s-%s", appCfg.ID, ipStr)
			if e.shouldEmitAlertLocked(key, sampleTime) {
				detectedAlerts = append(detectedAlerts, models.LeakAlert{
					ID:             newAlertID(),
					Timestamp:      sampleTime,
					AppName:        appCfg.Name,
					ProcessName:    "GeoFence",
					PID:            firstPID(pids),
					LocalEndpoint:  cStr,
					RemoteEndpoint: ipStr,
					Severity:       "ip_mismatch",
					Message:        fmt.Sprintf("%s 触发地理围栏告警：%s", appCfg.Name, geoViolation),
				})
			}
		}

		if exitIPDrift != "" {
			ipStr, cStr := "-", "?"
			if appProbe != nil {
				if appProbe.IP != "" {
					ipStr = appProbe.IP
				}
				if appProbe.Country != "" {
					cStr = appProbe.Country
				}
			}
			key := fmt.Sprintf("ipdrift-%s-%s", appCfg.ID, ipStr)
			if e.shouldEmitAlertLocked(key, sampleTime) {
				detectedAlerts = append(detectedAlerts, models.LeakAlert{
					ID:             newAlertID(),
					Timestamp:      sampleTime,
					AppName:        appCfg.Name,
					ProcessName:    "ExitIPLock",
					PID:            firstPID(pids),
					LocalEndpoint:  cStr,
					RemoteEndpoint: ipStr,
					Severity:       "ip_mismatch",
					Message:        fmt.Sprintf("%s 出口 IP 锁死告警：%s", appCfg.Name, exitIPDrift),
				})
			}
		}

		if isKillSwitchEffectivelyActive && appCfg.ProtectWithKillSwitch && len(pids) > 0 {
			proxyMissing := appCfg.RequireExplicitProxy && !appPortOpen && len(nonIPC) > 0
			geoTriggered := geoViolation != "" && len(nonIPC) > 0
			ipDriftTriggered := currentSettings.KillSwitchOnExitIPDrift && appCfg.FreezeOnExitIPChange && exitIPDrift != ""
			if hasDirectLeak || proxyMissing || geoTriggered || ipDriftTriggered {
				reason := fmt.Sprintf("本地代理 %d 已离线", resolvedPort)
				if hasDirectLeak {
					reason = fmt.Sprintf("检测到直连泄漏 (%s)", directLeaks[0].RemoteEndpoint())
				} else if ipDriftTriggered {
					reason = exitIPDrift
				} else if geoTriggered {
					reason = geoViolation
				}
				if ksAlert := e.enforceKillSwitchLocked(appCfg, pids, reason, sampleTime, currentSettings.KillSwitchAction); ksAlert != nil {
					detectedAlerts = append(detectedAlerts, *ksAlert)
				}
			}
		}

		if _, isFrozen := e.frozenApps[appCfg.ID]; isFrozen {
			if currentSettings.AutoResumeOnProxyRestore &&
				appPortOpen &&
				!hasDirectLeak &&
				geoViolation == "" &&
				(!currentSettings.KillSwitchOnExitIPDrift || exitIPDrift == "") {
				e.resumeFrozenAppLocked(appCfg.ID)
			} else if len(pids) == 0 {
				delete(e.frozenApps, appCfg.ID)
			}
		}

		_, stillFrozen := e.frozenApps[appCfg.ID]
		newSnapshots = append(newSnapshots, models.AppNetworkSnapshot{
			Config:                  appCfg,
			IsRunning:               len(pids) > 0,
			PIDs:                    pids,
			Connections:             nonIPC,
			LocalIPCConnections:     ipc,
			PrimaryRoute:            primaryRoute,
			HasDirectLeak:           hasDirectLeak,
			HasWebRTCLeak:           hasWebRTCLeak,
			HasTunnelOnlyWarning:    hasTunOnly,
			HasPartialTunnelWarning: hasPartialTun,
			ExplicitProxyCount:      explicitCount,
			TunConnectionsCount:     tunCount,
			ExplicitProxyProcesses:  explicitProcs,
			TunProcesses:            tunProcs,
			DirectLeakProcesses:     leakProcs,
			IsFrozen:                stillFrozen,
			AppExitProbe:            appProbe,
			GeoViolationMessage:     geoViolation,
			ExitIPDriftMessage:      exitIPDrift,
		})
	}

	safeBps := aggSpeedIn + aggSpeedOut
	leakBps := 0.0
	if anyAppHasLeak {
		leakBps = safeBps
		safeBps = 0
	}
	e.globalHistory = append(e.globalHistory, models.TrafficPoint{
		Timestamp:       sampleTime,
		BytesInPerSec:   aggSpeedIn,
		BytesOutPerSec:  aggSpeedOut,
		SafeBytesPerSec: safeBps,
		LeakBytesPerSec: leakBps,
	})
	if len(e.globalHistory) > 60 {
		e.globalHistory = e.globalHistory[len(e.globalHistory)-60:]
	}

	config.RecordSample(
		e.dailyStats,
		sampleTime,
		map[string]uint64{"system": aggDeltaIn},
		map[string]uint64{"system": aggDeltaOut},
		appNamesMap,
		activeSessionIDs,
		anyAppHasLeak,
		newLeakEvents,
		dt,
	)
	if sampleTime.Sub(e.lastStatsFlush) >= 30*time.Second {
		_ = config.SaveStats(e.dailyStats)
		e.lastStatsFlush = sampleTime
	}

	e.sessions = sortedSessionsTrimmed(e.sessionMap)
	e.snapshots = newSnapshots
	e.lastUpdated = sampleTime

	if len(detectedAlerts) > 0 {
		e.alerts = append(detectedAlerts, e.alerts...)
		if len(e.alerts) > 200 {
			e.alerts = e.alerts[:200]
		}
	}
	alertCB := e.OnLeakAlert
	needAudit := e.healthReport == nil || didHotReload
	e.mu.Unlock()

	if alertCB != nil {
		for _, a := range detectedAlerts {
			alertCB(a)
		}
	}

	if didHotReload {
		go func() {
			e.RunExitProbes()
			e.RunHealthAudit()
		}()
	} else if needAudit {
		e.RunHealthAudit()
	}

	if proxyTransitionedUp {
		if currentSettings.AutoResumeOnProxyRestore {
			e.ResumeAllFrozenApps()
		}
		go e.RunSlowDiagnostics()
	}

	_ = e.syncGuardProxy()
	e.notifySubscribers()
}

func (e *MonitorEngine) RunSlowDiagnostics() {
	e.RunExitProbes()
	// Session logs refresh at minute granularity; the probe cadence stays 15 s.
	if time.Since(e.lastAISessionScan) >= config.AISessionScanInterval {
		e.lastAISessionScan = time.Now()
		summary := config.ScanAISessions()
		e.mu.Lock()
		e.aiSessionSummary = summary
		e.mu.Unlock()
	}
	e.RunHealthAudit()
	e.notifySubscribers()
}

func (e *MonitorEngine) RunExitProbes() {
	e.mu.Lock()
	if e.isProbing {
		e.mu.Unlock()
		return
	}
	e.isProbing = true
	s := e.settings
	health := e.tunnelHealth
	var activeWebRTCApps []string
	for _, snap := range e.snapshots {
		if snap.HasWebRTCLeak {
			activeWebRTCApps = append(activeWebRTCApps, snap.Config.Name)
		}
	}
	e.mu.Unlock()

	defer func() {
		e.mu.Lock()
		e.isProbing = false
		e.mu.Unlock()
		e.notifySubscribers()
	}()

	var cRes, gRes *models.ExitProbeResult
	byApp := map[string]models.ExitProbeResult{}

	if health.ProxyPortOpen || health.ShadowrocketTunnelUp {
		pHost, pPort := health.DetectedProxyHost, health.DetectedProxyPort
		if !health.ProxyPortOpen {
			pHost, pPort = "", 0
		}
		r1 := probe.ProbeExitIP("Claude", "https://claude.ai/cdn-cgi/trace", pHost, pPort, s.ExpectedExitIP, s.ExpectedExitCountry)
		cRes = &r1
		r2 := probe.ProbeExitIP("Cloudflare", "https://1.1.1.1/cdn-cgi/trace", pHost, pPort, "", "")
		gRes = &r2

		cache := map[string]models.ExitProbeResult{
			fmt.Sprintf("%s:%d|https://claude.ai/cdn-cgi/trace", pHost, pPort): r1,
			fmt.Sprintf("%s:%d|https://1.1.1.1/cdn-cgi/trace", pHost, pPort):   r2,
		}
		for _, app := range s.MonitoredApps {
			if !app.Enabled {
				continue
			}
			u := strings.TrimSpace(app.ProbeURL)
			if u == "" {
				u = "https://1.1.1.1/cdn-cgi/trace"
			}
			if !strings.Contains(u, "://") {
				u = "https://" + u
			}
			h, p := app.ResolvedProxy(pHost, pPort)
			key := fmt.Sprintf("%s:%d|%s", h, p, u)
			if cached, ok := cache[key]; ok {
				byApp[app.ID] = cached
			} else {
				res := probe.ProbeExitIP(app.Name, u, h, p, "", "")
				cache[key] = res
				byApp[app.ID] = res
			}
		}
	}

	knownIPs := map[string]bool{}
	if cRes != nil && cRes.IP != "" {
		knownIPs[cRes.IP] = true
	}
	if gRes != nil && gRes.IP != "" {
		knownIPs[gRes.IP] = true
	}
	for _, r := range byApp {
		if r.IP != "" {
			knownIPs[r.IP] = true
		}
	}
	e.mu.RLock()
	existingQuality := e.exitIPQuality
	e.mu.RUnlock()

	var wRes models.WebRTCProbeResult
	var dnsRes *models.DNSLeakProbeResult
	var qualityRes *models.ExitIPQuality

	hasChannel := health.ProxyPortOpen || health.ShadowrocketTunnelUp
	pHost, pPort := health.DetectedProxyHost, health.DetectedProxyPort
	if !health.ProxyPortOpen {
		pHost, pPort = "", 0
	}
	exitCountryHint := ""
	curExitIP := ""
	if cRes != nil {
		exitCountryHint = cRes.Country
		curExitIP = cRes.IP
	} else if gRes != nil {
		exitCountryHint = gRes.Country
		curExitIP = gRes.IP
	}
	needQuality := hasChannel && (existingQuality == nil || (curExitIP != "" && existingQuality.IP != curExitIP))

	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		wRes = probe.ProbeWebRTCLeak(knownIPs, activeWebRTCApps)
	}()
	if hasChannel {
		wg.Add(1)
		go func() {
			defer wg.Done()
			d := probe.ProbeDNSLeak(pHost, pPort, exitCountryHint)
			dnsRes = &d
		}()
	}
	if needQuality {
		wg.Add(1)
		go func() {
			defer wg.Done()
			qualityRes = probe.ProbeExitIPQuality(pHost, pPort)
		}()
	}
	wg.Wait()

	e.mu.Lock()
	if cRes != nil {
		e.claudeProbe = cRes
		if cRes.LatencyMs != nil {
			config.RecordProbeLatency(e.dailyStats, *cRes.LatencyMs, time.Now())
		}
		if cRes.IP != "" && s.KillSwitchEnabled && s.KillSwitchOnExitIPDrift && e.pausedUntil == nil {
			if e.lastObservedGlobal != "" && e.lastObservedGlobal != cRes.IP {
				// Global IP jump detected; handled per-app on next sample / immediate check
			}
			e.lastObservedGlobal = cRes.IP
		}
	}
	if gRes != nil {
		e.generalProbe = gRes
	}
	for appID, r := range byApp {
		e.exitProbesByApp[appID] = r
		if r.IP != "" {
			if _, ok := e.lastStableIPByApp[appID]; !ok {
				e.lastStableIPByApp[appID] = r.IP
			}
		}
	}
	e.webRTCProbe = &wRes
	if dnsRes != nil {
		e.dnsLeakProbe = dnsRes
	}
	if qualityRes != nil {
		e.exitIPQuality = qualityRes
	}
	gp := e.guardProxy
	baselineClaude := e.lastStableIPByApp["claude"]
	e.mu.Unlock()

	if gp != nil && cRes != nil {
		var claudeApp models.MonitoredAppConfig
		for _, a := range s.MonitoredApps {
			if a.ID == "claude" {
				claudeApp = a
				break
			}
		}
		geoErr := classifier.EvaluateGeoFence(
			firstNonEmpty(claudeApp.ExpectedCountries, s.ExpectedExitCountry),
			claudeApp.ExpectedIPPrefix,
			cRes.IP,
			cRes.Country,
		)
		driftErr := classifier.EvaluateExitIPDrift(
			s.ExpectedExitIP,
			baselineClaude,
			cRes.IP,
			cRes.Country,
			claudeApp.FreezeOnExitIPChange || s.KillSwitchOnExitIPDrift,
		)
		if geoErr != "" || driftErr != "" {
			gp.InvalidateCache(firstNonEmpty(driftErr, geoErr))
			gp.KillActiveProtectedTunnels(firstNonEmpty(driftErr, geoErr))
		}
	}
	_ = e.syncGuardProxy()
}

func (e *MonitorEngine) RunHealthAudit() {
	e.mu.RLock()
	s := e.settings
	h := e.tunnelHealth
	snaps := e.snapshots
	cProbe := e.claudeProbe
	wProbe := e.webRTCProbe
	dProbe := e.dnsLeakProbe
	qInfo := e.exitIPQuality
	e.mu.RUnlock()

	rep := audit.RunAuditWithExtras(s, h, snaps, cProbe, wProbe, audit.AuditExtras{
		DNSLeak:     dProbe,
		ExitQuality: qInfo,
	})
	e.mu.Lock()
	e.healthReport = &rep
	e.mu.Unlock()
	e.notifySubscribers()
}

func (e *MonitorEngine) RunDryRun() models.DryRunReport {
	e.mu.RLock()
	s := e.settings
	h := e.tunnelHealth
	e.mu.RUnlock()

	rep := audit.RunKillSwitchDryRun(s, h)
	e.mu.Lock()
	e.dryRunReport = &rep
	e.mu.Unlock()
	e.notifySubscribers()
	return rep
}

func (e *MonitorEngine) ResumeAllFrozenApps() {
	e.mu.Lock()
	var ids []string
	for k := range e.frozenApps {
		ids = append(ids, k)
	}
	for _, id := range ids {
		e.resumeFrozenAppLocked(id)
	}
	e.mu.Unlock()
	e.notifySubscribers()
}

func (e *MonitorEngine) ResumeApp(appID string) {
	e.mu.Lock()
	e.resumeFrozenAppLocked(appID)
	e.mu.Unlock()
	e.notifySubscribers()
}

func (e *MonitorEngine) resumeFrozenAppLocked(appID string) {
	info, ok := e.frozenApps[appID]
	if !ok {
		return
	}
	_ = platform.ResumeProcesses(info.PIDs)
	delete(e.frozenApps, appID)
	e.alerts = append([]models.LeakAlert{{
		ID:             newAlertID(),
		Timestamp:      time.Now(),
		AppName:        info.AppName,
		ProcessName:    info.AppName,
		PID:            firstPID(info.PIDs),
		LocalEndpoint:  "KillSwitch",
		RemoteEndpoint: "ProxyRestored",
		Severity:       "info",
		Message:        fmt.Sprintf("通道与出口校验通过，已自动解冻恢复 %s", info.AppName),
	}}, e.alerts...)
}

func (e *MonitorEngine) enforceKillSwitchLocked(
	appCfg models.MonitoredAppConfig,
	pids []int32,
	reason string,
	now time.Time,
	action models.KillSwitchAction,
) *models.LeakAlert {
	switch action {
	case models.KillSwitchFreeze:
		if _, already := e.frozenApps[appCfg.ID]; already {
			return nil
		}
		affected := platform.FreezeProcesses(pids)
		if len(affected) == 0 {
			return nil
		}
		e.frozenApps[appCfg.ID] = models.FrozenAppInfo{
			ID:       appCfg.ID,
			AppName:  appCfg.Name,
			PIDs:     affected,
			FrozenAt: now,
			Reason:   reason,
		}
		return &models.LeakAlert{
			ID:             newAlertID(),
			Timestamp:      now,
			AppName:        appCfg.Name,
			ProcessName:    "KillSwitch",
			PID:            affected[0],
			LocalEndpoint:  "Suspend",
			RemoteEndpoint: reason,
			Severity:       "kill_switch",
			Message:        fmt.Sprintf("Kill Switch 已冻结 %s (%d 个进程)：%s", appCfg.Name, len(affected), reason),
		}

	case models.KillSwitchTerminate:
		key := fmt.Sprintf("ks-term-%s", appCfg.ID)
		if !e.shouldEmitAlertLocked(key, now) {
			return nil
		}
		affected := platform.TerminateProcesses(pids)
		if len(affected) == 0 {
			return nil
		}
		return &models.LeakAlert{
			ID:             newAlertID(),
			Timestamp:      now,
			AppName:        appCfg.Name,
			ProcessName:    "KillSwitch",
			PID:            affected[0],
			LocalEndpoint:  "Terminate",
			RemoteEndpoint: reason,
			Severity:       "kill_switch",
			Message:        fmt.Sprintf("Kill Switch 已强退 %s (%d 个进程)：%s", appCfg.Name, len(affected), reason),
		}

	default:
		return nil
	}
}

func (e *MonitorEngine) shouldEmitAlertLocked(key string, now time.Time) bool {
	if last, ok := e.lastAlertCooldown[key]; ok {
		if now.Sub(last) < 60*time.Second {
			return false
		}
	}
	e.lastAlertCooldown[key] = now
	return true
}

func newAlertID() string {
	b := make([]byte, 6)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

func firstPID(pids []int32) int32 {
	if len(pids) > 0 {
		return pids[0]
	}
	return 0
}

func sortedSessionsTrimmed(m map[string]models.NetworkSessionRecord) []models.NetworkSessionRecord {
	out := make([]models.NetworkSessionRecord, 0, len(m))
	for _, v := range m {
		out = append(out, v)
	}
	// Sort active first, then most recent
	for i := 0; i < len(out); i++ {
		for j := i + 1; j < len(out); j++ {
			swap := false
			if out[i].IsActive != out[j].IsActive {
				swap = !out[i].IsActive && out[j].IsActive
			} else if out[j].LastSeen.After(out[i].LastSeen) {
				swap = true
			}
			if swap {
				out[i], out[j] = out[j], out[i]
			}
		}
	}
	if len(out) > 300 {
		out = out[:300]
		for k := range m {
			keep := false
			for _, v := range out {
				if v.ID == k {
					keep = true
					break
				}
			}
			if !keep {
				delete(m, k)
			}
		}
	}
	return out
}

func (e *MonitorEngine) syncGuardProxy() error {
	if e.guardProxy == nil {
		return nil
	}
	e.mu.RLock()
	s := e.settings
	h := e.tunnelHealth
	paused := e.pausedUntil
	baselineClaude := e.lastStableIPByApp["claude"]
	curPort := e.guardRunPort
	e.mu.RUnlock()

	desiredPort := s.GuardProxyPort
	if desiredPort < 1024 || desiredPort > 65535 {
		desiredPort = 18999
	}

	var claudeCfg models.MonitoredAppConfig
	for _, a := range s.MonitoredApps {
		if a.ID == "claude" {
			claudeCfg = a
			break
		}
	}
	upHost, upPort := h.DetectedProxyHost, h.DetectedProxyPort
	upOpen := h.ProxyPortOpen
	if claudeCfg.HasCustomProxy() {
		upHost, upPort = claudeCfg.ResolvedProxy(upHost, upPort)
	}
	expCountries := strings.TrimSpace(claudeCfg.ExpectedCountries)
	if expCountries == "" {
		expCountries = strings.TrimSpace(s.ExpectedExitCountry)
	}
	ttl := time.Duration(s.GuardProxyCacheTTLSeconds * float64(time.Second))
	if s.GuardProxyStrictNoCache {
		ttl = 0
	} else if ttl < 500*time.Millisecond {
		ttl = 3 * time.Second
	}

	e.guardProxy.UpdateConfig(guardproxy.Config{
		ListenPort:            desiredPort,
		UpstreamHost:          upHost,
		UpstreamPort:          upPort,
		UpstreamOpen:          upOpen,
		ExpectedCountries:     expCountries,
		ExpectedIPPrefix:      claudeCfg.ExpectedIPPrefix,
		ExpectedExitIP:        s.ExpectedExitIP,
		BaselineExitIP:        baselineClaude,
		EnforceIPDrift:        claudeCfg.FreezeOnExitIPChange || s.KillSwitchOnExitIPDrift,
		KillSwitchPausedUntil: paused,
		CacheTTL:              ttl,
		StrictNoCache:         s.GuardProxyStrictNoCache,
	})

	isRunning := e.guardProxy.Status().Running
	if s.GuardProxyEnabled {
		if !isRunning || curPort != desiredPort {
			if err := e.guardProxy.Start(desiredPort); err != nil {
				return err
			}
			e.mu.Lock()
			e.guardRunPort = desiredPort
			e.mu.Unlock()
		}
	} else if isRunning {
		e.guardProxy.Stop()
		e.mu.Lock()
		e.guardRunPort = 0
		e.mu.Unlock()
	}
	return nil
}

func (e *MonitorEngine) handleGuardProxyBlocked(ev guardproxy.BlockEvent) {
	now := ev.At
	if now.IsZero() {
		now = time.Now()
	}
	e.mu.Lock()
	var claudeCfg *models.MonitoredAppConfig
	for i := range e.settings.MonitoredApps {
		if e.settings.MonitoredApps[i].ID == "claude" {
			cp := e.settings.MonitoredApps[i]
			claudeCfg = &cp
			break
		}
	}
	msg := fmt.Sprintf("安全闸门事前已阻断 %s：%s（0 字节外泄，已切断 %d 条活跃通道）", ev.Host, ev.Reason, ev.KilledTunnels)
	alert := models.LeakAlert{
		ID:             newAlertID(),
		Timestamp:      now,
		AppName:        "Claude",
		ProcessName:    "GuardGate",
		LocalEndpoint:  fmt.Sprintf(":%d", e.settings.GuardProxyPort),
		RemoteEndpoint: ev.Host,
		Severity:       "ip_mismatch",
		Message:        msg,
	}
	var ksAlert *models.LeakAlert
	isKillSwitchOn := e.settings.KillSwitchEnabled && e.pausedUntil == nil
	if claudeCfg != nil && claudeCfg.Enabled && claudeCfg.ProtectWithKillSwitch && isKillSwitchOn {
		for _, snap := range e.snapshots {
			if snap.Config.ID == "claude" && len(snap.PIDs) > 0 {
				ksAlert = e.enforceKillSwitchLocked(*claudeCfg, snap.PIDs, "安全闸门事前拦截: "+ev.Reason, now, e.settings.KillSwitchAction)
				break
			}
		}
	}
	if ksAlert != nil {
		e.alerts = append([]models.LeakAlert{*ksAlert, alert}, e.alerts...)
	} else {
		e.alerts = append([]models.LeakAlert{alert}, e.alerts...)
	}
	if len(e.alerts) > 200 {
		e.alerts = e.alerts[:200]
	}
	alertCB := e.OnLeakAlert
	e.mu.Unlock()

	if alertCB != nil {
		alertCB(alert)
		if ksAlert != nil {
			alertCB(*ksAlert)
		}
	}
	e.notifySubscribers()
}

func (e *MonitorEngine) guardNodeWatcherLoop() {
	ticker := time.NewTicker(1500 * time.Millisecond)
	defer ticker.Stop()
	for {
		select {
		case <-e.stopCh:
			return
		case <-ticker.C:
		}
		if e.guardProxy == nil || !e.guardProxy.Status().Running {
			continue
		}
		snap := proxyctl.ListGroups()
		if !snap.Available || len(snap.Groups) == 0 {
			continue
		}
		var changedDesc string
		e.mu.Lock()
		for _, g := range snap.Groups {
			if !g.CanSwitch {
				continue
			}
			prev, seen := e.lastControllerNow[g.Name]
			e.lastControllerNow[g.Name] = g.Now
			if seen && prev != "" && prev != g.Now {
				changedDesc = fmt.Sprintf("%s: %s → %s", g.Name, prev, g.Now)
			}
		}
		if changedDesc != "" {
			e.guardNotice = "检测到代理策略组切换 (" + changedDesc + ")，已立即失效闸门缓存并切断旧连接"
		}
		e.mu.Unlock()

		if changedDesc != "" {
			e.guardProxy.InvalidateCache(changedDesc)
			e.guardProxy.KillActiveProtectedTunnels("代理节点切换: " + changedDesc)
			e.notifySubscribers()
			go e.RunExitProbes()
		}
	}
}

func (e *MonitorEngine) SetGuardProxyConfig(enabled bool, port int, cacheTTL float64, strictNoCache bool, failClosed bool) error {
	if port < 1024 || port > 65535 {
		port = 18999
	}
	if cacheTTL < 0.5 {
		cacheTTL = 3.0
	}
	if cacheTTL > 30.0 {
		cacheTTL = 30.0
	}

	e.mu.Lock()
	s := e.settings
	s.GuardProxyEnabled = enabled
	s.GuardProxyPort = port
	s.GuardProxyCacheTTLSeconds = cacheTTL
	s.GuardProxyStrictNoCache = strictNoCache
	s.GuardProxyFailClosedOnQuit = failClosed
	e.settings = s
	e.mu.Unlock()

	_ = config.Save(s)
	e.mu.Lock()
	e.lastConfigModTime = config.ConfigModTime()
	e.mu.Unlock()

	err := e.syncGuardProxy()
	e.RefreshSample()
	e.RunHealthAudit()
	e.notifySubscribers()
	return err
}

func (e *MonitorEngine) BindClaudeToGuardProxy(bind bool) (string, error) {
	e.mu.RLock()
	s := e.settings
	h := e.tunnelHealth
	e.mu.RUnlock()

	gPort := s.GuardProxyPort
	if gPort < 1024 || gPort > 65535 {
		gPort = 18999
	}

	if bind {
		if !s.GuardProxyEnabled || (e.guardProxy != nil && !e.guardProxy.Status().Running) {
			if err := e.SetGuardProxyConfig(true, gPort, s.GuardProxyCacheTTLSeconds, s.GuardProxyStrictNoCache, s.GuardProxyFailClosedOnQuit); err != nil {
				return "", fmt.Errorf("启动安全闸门失败: %w", err)
			}
		}
		_, _ = config.Snapshot("bind claude to guard proxy", []string{config.ClaudeSettingsPath()}, "")
		msg, err := config.ToggleClaudeCLIProxyLock(true, "127.0.0.1", gPort)
		if err != nil {
			return "", err
		}
		e.RefreshSample()
		e.RunHealthAudit()
		e.notifySubscribers()
		return msg + "（安全闸门事前 0 漏网）", nil
	}

	// Restore to upstream proxy if online, otherwise unbind
	_, _ = config.Snapshot("unbind claude from guard proxy", []string{config.ClaudeSettingsPath()}, "")
	var msg string
	var err error
	if h.DetectedProxyPort > 0 && h.DetectedProxyPort != gPort {
		upHost := h.DetectedProxyHost
		if upHost == "" {
			upHost = "127.0.0.1"
		}
		msg, err = config.ToggleClaudeCLIProxyLock(true, upHost, h.DetectedProxyPort)
	} else {
		msg, err = config.ToggleClaudeCLIProxyLock(false, "", 0)
	}
	if err != nil {
		return "", err
	}
	e.RefreshSample()
	e.RunHealthAudit()
	e.notifySubscribers()
	return msg, nil
}

func (e *MonitorEngine) RunGuardProxyDrill() guardproxy.DrillResult {
	if e.guardProxy == nil {
		return guardproxy.DrillResult{Passed: false, Detail: "安全闸门未初始化"}
	}
	return e.guardProxy.RunDrill()
}

func firstNonEmpty(a, b string) string {
	if strings.TrimSpace(a) != "" {
		return a
	}
	return b
}

func copyProbesMap(m map[string]models.ExitProbeResult) map[string]models.ExitProbeResult {
	out := make(map[string]models.ExitProbeResult, len(m))
	for k, v := range m {
		out[k] = v
	}
	return out
}

func copyFrozenMap(m map[string]models.FrozenAppInfo) map[string]models.FrozenAppInfo {
	out := make(map[string]models.FrozenAppInfo, len(m))
	for k, v := range m {
		out[k] = v
	}
	return out
}

func copyStatsMap(m map[string]models.DailyStatsRecord) map[string]models.DailyStatsRecord {
	out := make(map[string]models.DailyStatsRecord, len(m))
	for k, v := range m {
		out[k] = v
	}
	return out
}
