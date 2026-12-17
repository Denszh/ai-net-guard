import AppKit
import Foundation
import Network
import SwiftUI
import UserNotifications

@MainActor
final class MonitorEngine: ObservableObject {
    static weak var activeShared: MonitorEngine?

    @Published var settings: AppSettings
    @Published var snapshots: [AppNetworkSnapshot] = []
    @Published var tunnelHealth = TunnelHealth()
    @Published var claudeProbe: ExitProbeResult?
    @Published var generalProbe: ExitProbeResult?
    @Published var exitProbesByApp: [String: ExitProbeResult] = [:]
    @Published var alerts: [LeakAlert] = []
    @Published var sessions: [NetworkSessionRecord] = []
    @Published var globalHistory: [TrafficPoint] = []
    @Published var frozenApps: [String: FrozenAppInfo] = [:]
    @Published var dailyStats: [String: DailyStatsRecord] = StatsStore.load()
    @Published var healthReport: HealthAuditReport?
    @Published var dryRunReport: DryRunReport?
    @Published var isRunningDryRun: Bool = false
    @Published var claudeSetupFeedback: String? = nil
    @Published var isRunningClaudeSetup: Bool = false
    @Published var isPanelPinned: Bool = false
    @Published var isPanelVisible: Bool = false
    @Published var isDashboardVisible: Bool = false
    @Published var aiSessionSummary: AISessionSummary = .empty
    @Published var lastUpdated: Date = Date()
    @Published var isProbing: Bool = false
    @Published var killSwitchPausedUntil: Date? = nil
    @Published var killSwitchPauseRemainingSec: Int = 0
    @Published var isGuardEscorting: Bool = false
    @Published var networkGuardNotice: String? = nil
    @Published var webRTCProbe: WebRTCProbeResult? = nil
    @Published var dnsLeakProbe: DNSLeakProbeResult? = nil
    @Published var exitIPQuality: ExitIPQuality? = nil
    @Published var guardProxyStatus: GuardProxyStatus = .idle
    @Published var guardDrillResult: GuardProxyDrillResult? = nil
    @Published var claudeGateBindFeedback: String? = nil

    private var prevPidBytes: [Int32: (bytesIn: UInt64, bytesOut: UInt64)] = [:]
    private var prevSampleTime: Date?
    private var lastStatsFlush: Date = Date()
    private var lastAISessionScanAt: Date = .distantPast
    private var historyByApp: [String: [TrafficPoint]] = [:]
    private var sessionMap: [String: NetworkSessionRecord] = [:]
    private var lastAlertCooldown: [String: Date] = [:]
    private var wasProxyOpen: Bool = false
    private var lastProxyReconnectAt: Date? = nil
    private var lastKnownConfigModDate: Date?
    private var lastStableExitIPByApp: [String: String] = [:]
    private var lastObservedGlobalExitIP: String?
    private var lastControllerNowByGroup: [String: String] = [:]
    private var runningGuardPort: Int = 0
    private let guardProxyServer = GuardProxyServer()
    private var pathMonitor: NWPathMonitor?
    private var pathDebounceTask: Task<Void, Never>?
    private var hasHandledInitialPath: Bool = false
    private var pauseCountdownTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var wakeEscortTask: Task<Void, Never>?

    private var fastTask: Task<Void, Never>?
    private var slowTask: Task<Void, Never>?
    private var guardNodeWatchTask: Task<Void, Never>?
    private var settingsGeneration: UInt64 = 0
    private var pendingExitProbeAfterCurrent: Bool = false
    private var probeWaiters: [CheckedContinuation<Void, Never>] = []
    private var dailyStatsBuffer: [String: DailyStatsRecord] = [:]
    private var globalHistoryBuffer: [TrafficPoint] = []
    private var lastNettopAt: Date?
    private var lastNettopBytes: [Int32: (bytesIn: UInt64, bytesOut: UInt64)] = [:]

    var isUIVisible: Bool { isPanelVisible || isDashboardVisible }

    init(startLoops: Bool = true) {
        self.settings = ConfigStore.load()
        self.lastKnownConfigModDate = ConfigStore.configModificationDate()
        self.dailyStatsBuffer = self.dailyStats
        MonitorEngine.activeShared = self
        self.guardProxyServer.setBlockHandler { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleGuardProxyBlock(event)
            }
        }
        if startLoops {
            requestNotificationPermissionIfNeeded()
            startMonitoring()
        }
    }

    func setPanelVisible(_ visible: Bool) {
        guard isPanelVisible != visible else { return }
        isPanelVisible = visible
        if visible {
            syncUIStateOnVisible()
        }
    }

    func setDashboardVisible(_ visible: Bool) {
        guard isDashboardVisible != visible else { return }
        isDashboardVisible = visible
        if visible {
            syncUIStateOnVisible()
        }
    }

    private func syncUIStateOnVisible() {
        if globalHistory != globalHistoryBuffer {
            globalHistory = globalHistoryBuffer
        }
        if dailyStats != dailyStatsBuffer {
            dailyStats = dailyStatsBuffer
        }
        lastUpdated = Date()
    }

    func requestNotificationPermissionIfNeeded() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func startMonitoring() {
        stopMonitoring()
        syncGuardProxy()

        fastTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.refreshSample()
                let delay = max(1.0, self.settings.refreshIntervalSeconds)
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }

        slowTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.runSlowDiagnostics()
                let delay = max(5.0, self.settings.exitProbeIntervalSeconds)
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }

        guardNodeWatchTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if Task.isCancelled { break }
                if self.guardProxyStatus.running {
                    await self.pollControllerNodeChangeForGuardProxy()
                }
            }
        }

        let monitor = NWPathMonitor()
        hasHandledInitialPath = false
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.hasHandledInitialPath {
                    self.hasHandledInitialPath = true
                    return
                }
                self.pathDebounceTask?.cancel()
                self.pathDebounceTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard let self, !Task.isCancelled else { return }
                    self.triggerWakeOrNetworkGuard(reason: "网络切换")
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "ai.netguard.pathmonitor", qos: .utility))
        pathMonitor = monitor

        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.triggerWakeOrNetworkGuard(reason: "系统唤醒")
                }
            }
        }
    }

    func stopMonitoring() {
        fastTask?.cancel()
        slowTask?.cancel()
        guardNodeWatchTask?.cancel()
        pathDebounceTask?.cancel()
        wakeEscortTask?.cancel()
        pauseCountdownTask?.cancel()
        pathMonitor?.cancel()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        fastTask = nil
        slowTask = nil
        guardNodeWatchTask = nil
        pathDebounceTask = nil
        wakeEscortTask = nil
        pauseCountdownTask = nil
        pathMonitor = nil
    }

    func updateSettings(_ newSettings: AppSettings) {
        let old = settings
        let onlyVisualChange =
            old.autoDetectProxy == newSettings.autoDetectProxy &&
            old.proxyHost == newSettings.proxyHost &&
            old.proxyPort == newSettings.proxyPort &&
            old.expectedExitIP == newSettings.expectedExitIP &&
            old.expectedExitCountry == newSettings.expectedExitCountry &&
            old.refreshIntervalSeconds == newSettings.refreshIntervalSeconds &&
            old.exitProbeIntervalSeconds == newSettings.exitProbeIntervalSeconds &&
            old.killSwitchEnabled == newSettings.killSwitchEnabled &&
            old.killSwitchAction == newSettings.killSwitchAction &&
            old.autoResumeOnProxyRestore == newSettings.autoResumeOnProxyRestore &&
            old.killSwitchOnExitIPDrift == newSettings.killSwitchOnExitIPDrift &&
            old.autoCheckUpdates == newSettings.autoCheckUpdates &&
            old.autoDownloadUpdates == newSettings.autoDownloadUpdates &&
            old.receiveBetaUpdates == newSettings.receiveBetaUpdates &&
            old.guardProxyEnabled == newSettings.guardProxyEnabled &&
            old.guardProxyPort == newSettings.guardProxyPort &&
            old.guardProxyCacheTTLSeconds == newSettings.guardProxyCacheTTLSeconds &&
            old.guardProxyStrictNoCache == newSettings.guardProxyStrictNoCache &&
            old.guardProxyFailClosedOnQuit == newSettings.guardProxyFailClosedOnQuit &&
            old.monitoredApps == newSettings.monitoredApps

        let intervalChanged = newSettings.refreshIntervalSeconds != old.refreshIntervalSeconds
            || newSettings.exitProbeIntervalSeconds != old.exitProbeIntervalSeconds
        let proxyOrGeoChanged = newSettings.proxyHost != old.proxyHost
            || newSettings.proxyPort != old.proxyPort
            || newSettings.autoDetectProxy != old.autoDetectProxy
            || newSettings.expectedExitIP != old.expectedExitIP
            || newSettings.expectedExitCountry != old.expectedExitCountry
            || newSettings.killSwitchOnExitIPDrift != old.killSwitchOnExitIPDrift
            || newSettings.guardProxyEnabled != old.guardProxyEnabled
            || newSettings.guardProxyPort != old.guardProxyPort
            || newSettings.guardProxyCacheTTLSeconds != old.guardProxyCacheTTLSeconds
            || newSettings.guardProxyStrictNoCache != old.guardProxyStrictNoCache
            || newSettings.monitoredApps != old.monitoredApps

        if !onlyVisualChange || newSettings.monitoredApps != old.monitoredApps {
            settingsGeneration &+= 1
        }

        let newExpectedIP = newSettings.expectedExitIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldExpectedIP = old.expectedExitIP.trimmingCharacters(in: .whitespacesAndNewlines)
        if newExpectedIP != oldExpectedIP, !newExpectedIP.isEmpty {
            lastObservedGlobalExitIP = newExpectedIP
            for app in newSettings.monitoredApps where !app.hasCustomProxy {
                lastStableExitIPByApp[app.id] = newExpectedIP
            }
        }

        let enabledAppIds = Set(newSettings.monitoredApps.filter(\.enabled).map(\.id))
        snapshots.removeAll { !enabledAppIds.contains($0.id) }
        exitProbesByApp = exitProbesByApp.filter { enabledAppIds.contains($0.key) }
        for disabledId in Array(frozenApps.keys) where !enabledAppIds.contains(disabledId) {
            resumeFrozenApp(appId: disabledId)
        }

        if newSettings.expectedExitIP != old.expectedExitIP || newSettings.expectedExitCountry != old.expectedExitCountry,
           let existingProbe = claudeProbe {
            let expIP = newSettings.expectedExitIP.trimmingCharacters(in: .whitespacesAndNewlines)
            let expCountry = newSettings.expectedExitCountry.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let updatedMatch: Bool?
            if expIP.isEmpty && expCountry.isEmpty {
                updatedMatch = nil
            } else {
                let ipMatch = expIP.isEmpty || existingProbe.ip == expIP
                let countryMatch = expCountry.isEmpty || existingProbe.country?.uppercased() == expCountry
                updatedMatch = ipMatch && countryMatch
            }
            claudeProbe = ExitProbeResult(
                targetName: existingProbe.targetName,
                ip: existingProbe.ip,
                country: existingProbe.country,
                colo: existingProbe.colo,
                latencyMs: existingProbe.latencyMs,
                error: existingProbe.error,
                checkedAt: existingProbe.checkedAt,
                matchesExpected: updatedMatch
            )
        }

        if !snapshots.isEmpty {
            let hasChannel = tunnelHealth.proxyPortOpen || tunnelHealth.shadowrocketTunnelUp
            let appById = Dictionary(uniqueKeysWithValues: newSettings.monitoredApps.map { ($0.id, $0) })
            snapshots = snapshots.map { snap in
                let updatedCfg = appById[snap.id] ?? snap.config
                let appPortOpen: Bool = updatedCfg.hasCustomProxy
                    ? (snap.appExitProbe?.ip != nil || hasChannel)
                    : hasChannel
                let appProbe = exitProbesByApp[updatedCfg.id] ?? (updatedCfg.id == "claude" ? claudeProbe : (snap.appExitProbe ?? generalProbe))
                let geoViolation = (appPortOpen && updatedCfg.probeReflectsAppExit)
                    ? NetworkClassifier.evaluateGeoFence(
                        expectedCountries: updatedCfg.expectedCountries,
                        expectedIPPrefix: updatedCfg.expectedIPPrefix,
                        actualIP: appProbe?.ip,
                        actualCountry: appProbe?.country
                    )
                    : nil
                let effectiveExpectedIP = updatedCfg.hasCustomProxy ? "" : newExpectedIP
                let exitIPDrift = appPortOpen
                    ? NetworkClassifier.evaluateExitIPDrift(
                        expectedExitIP: effectiveExpectedIP,
                        lastStableIP: lastStableExitIPByApp[updatedCfg.id],
                        actualIP: appProbe?.ip,
                        actualCountry: appProbe?.country,
                        strictLockEnabled: updatedCfg.freezeOnExitIPChange
                    )
                    : nil
                return snap.withUpdatedPolicy(
                    config: updatedCfg,
                    geoViolationMessage: geoViolation,
                    exitIPDriftMessage: exitIPDrift
                )
            }
        }

        settings = newSettings
        ConfigStore.save(newSettings)
        lastKnownConfigModDate = ConfigStore.configModificationDate()
        syncGuardProxy()

        if newSettings.autoCheckUpdates != old.autoCheckUpdates {
            UpdateManager.shared.rescheduleBackgroundChecks(engine: self)
        }

        if newSettings.autoDownloadUpdates && !old.autoDownloadUpdates,
           let pending = UpdateManager.shared.availableUpdate {
            let pHost = tunnelHealth.proxyPortOpen ? tunnelHealth.detectedProxyHost : nil
            let pPort = tunnelHealth.proxyPortOpen ? tunnelHealth.detectedProxyPort : nil
            Task {
                await UpdateManager.shared.stageUpdateSilently(
                    release: pending,
                    proxyHost: pHost,
                    proxyPort: pPort
                )
            }
        }

        if onlyVisualChange {
            return
        }

        if intervalChanged {
            startMonitoring()
        } else {
            Task {
                await refreshSample()
                if proxyOrGeoChanged {
                    await runExitProbes()
                }
                await runHealthAudit()
            }
        }
    }

    func refreshSample() async {
        var didHotReloadConfig = false
        if let diskModDate = ConfigStore.configModificationDate(),
           diskModDate > (lastKnownConfigModDate ?? .distantPast) {
            let reloaded = ConfigStore.load()
            lastKnownConfigModDate = diskModDate
            if reloaded != settings {
                settings = reloaded
                didHotReloadConfig = true
            }
        }

        let currentSettings = settings
        let sampleGen = settingsGeneration
        let sampleTime = Date()
        let uiVisible = isUIVisible
        let shouldPollNettopNow = uiVisible
            || currentSettings.menuBarDisplayMode.showsSpeed
            || prevSampleTime == nil
            || sampleTime.timeIntervalSince(lastNettopAt ?? .distantPast) >= 15.0
        let cachedNettop = lastNettopBytes

        let collected = await Task.detached(priority: .utility) { () -> (
            TunnelHealth,
            [Int32: String],
            [Int32: String],
            [String: [ConnectionRecord]],
            [Int32: (bytesIn: UInt64, bytesOut: UInt64)],
            Bool,
            [String: Bool]
        ) in
            async let healthTask = SystemCollectors.collectTunnelHealth(settings: currentSettings)
            async let procTask = SystemCollectors.collectProcessMap(apps: currentSettings.monitoredApps)

            let health = await healthTask
            let (pidToAppId, pidToName) = await procTask

            let didSampleNettop = !pidToAppId.isEmpty && shouldPollNettopNow
            let nettop: [Int32: (bytesIn: UInt64, bytesOut: UInt64)] = {
                if pidToAppId.isEmpty { return [:] }
                if didSampleNettop { return SystemCollectors.collectNettopBytes() }
                return cachedNettop
            }()

            var customProxyByApp: [String: (host: String, port: Int)] = [:]
            var customPortStatus: [String: Bool] = [:]
            for app in currentSettings.monitoredApps where app.enabled && app.hasCustomProxy {
                let resolved = app.resolvedProxy(globalHost: health.detectedProxyHost, globalPort: health.detectedProxyPort)
                customProxyByApp[app.id] = resolved
                let portKey = "\(resolved.host):\(resolved.port)"
                if customPortStatus[portKey] == nil {
                    customPortStatus[portKey] = SystemCollectors.checkTCPPort(host: resolved.host, port: resolved.port)
                }
            }

            let conns = SystemCollectors.collectConnections(
                pidToAppId: pidToAppId,
                pidToName: pidToName,
                proxyHost: health.detectedProxyHost,
                proxyPort: health.detectedProxyPort,
                tunnelHealth: health,
                customProxyByApp: customProxyByApp
            )
            return (health, pidToAppId, pidToName, conns, nettop, didSampleNettop, customPortStatus)
        }.value

        let (health, pidToAppId, _, connectionsByApp, nettopBytes, didSampleNettop, customPortStatus) = collected
        if sampleGen != settingsGeneration {
            return
        }
        if didSampleNettop {
            lastNettopBytes = nettopBytes
            lastNettopAt = sampleTime
        }

        let hasChannel = health.proxyPortOpen || health.shadowrocketTunnelUp
        let proxyTransitionedUp = !wasProxyOpen && hasChannel
        if proxyTransitionedUp {
            lastProxyReconnectAt = sampleTime
        }
        wasProxyOpen = hasChannel
        if tunnelHealth != health {
            tunnelHealth = health
        }

        let dt = prevSampleTime.map { max(0.5, sampleTime.timeIntervalSince($0)) } ?? currentSettings.refreshIntervalSeconds

        var pidsByApp: [String: [Int32]] = [:]
        for (pid, appId) in pidToAppId {
            pidsByApp[appId, default: []].append(pid)
        }

        for key in sessionMap.keys {
            sessionMap[key]?.isActive = false
        }

        var newSnapshots: [AppNetworkSnapshot] = []
        var detectedAlerts: [LeakAlert] = []
        var aggSpeedIn: Double = 0
        var aggSpeedOut: Double = 0
        var aggSafeSpeed: Double = 0
        var aggLeakSpeed: Double = 0
        var deltaInByApp: [String: UInt64] = [:]
        var deltaOutByApp: [String: UInt64] = [:]
        var appNamesMap: [String: String] = [:]
        var activeSessionIds: [String] = []
        var anyAppHasLeak = false
        var newLeakEvents = 0

        for appConfig in currentSettings.monitoredApps where appConfig.enabled {
            appNamesMap[appConfig.id] = appConfig.name
            let pids = (pidsByApp[appConfig.id] ?? []).sorted()
            let allRecords = connectionsByApp[appConfig.id] ?? []
            let nonIPC = allRecords.filter { $0.routeKind != .localIPC }
                .sorted { $0.routeKind.priorityRank > $1.routeKind.priorityRank }
            let ipc = allRecords.filter { $0.routeKind == .localIPC }

            var totalIn: UInt64 = 0
            var totalOut: UInt64 = 0
            var deltaIn: UInt64 = 0
            var deltaOut: UInt64 = 0

            for pid in pids {
                if let current = nettopBytes[pid] {
                    totalIn += current.bytesIn
                    totalOut += current.bytesOut
                    if let prev = prevPidBytes[pid] {
                        if current.bytesIn >= prev.bytesIn {
                            deltaIn += (current.bytesIn - prev.bytesIn)
                        }
                        if current.bytesOut >= prev.bytesOut {
                            deltaOut += (current.bytesOut - prev.bytesOut)
                        }
                    }
                }
            }

            let speedIn = Double(deltaIn) / dt
            let speedOut = Double(deltaOut) / dt
            deltaInByApp[appConfig.id] = deltaIn
            deltaOutByApp[appConfig.id] = deltaOut

            aggSpeedIn += speedIn
            aggSpeedOut += speedOut

            for conn in nonIPC {
                let sKey = "\(appConfig.id)-\(conn.remoteEndpoint)"
                activeSessionIds.append(sKey)
                if var existing = sessionMap[sKey] {
                    existing.lastSeen = sampleTime
                    existing.hitCount += 1
                    existing.isActive = true
                    existing.routeKind = conn.routeKind
                    existing.processName = conn.processName
                    sessionMap[sKey] = existing
                } else {
                    sessionMap[sKey] = NetworkSessionRecord(
                        id: sKey,
                        appId: appConfig.id,
                        appName: appConfig.name,
                        processName: conn.processName,
                        proto: conn.proto,
                        remoteEndpoint: conn.remoteEndpoint,
                        routeKind: conn.routeKind,
                        firstSeen: sampleTime,
                        lastSeen: sampleTime,
                        hitCount: 1,
                        isActive: true
                    )
                }
            }

            let primaryRoute = (nonIPC.isEmpty ? ipc : nonIPC)
                .max(by: { $0.routeKind.priorityRank < $1.routeKind.priorityRank })?
                .routeKind

            let directLeakConns = nonIPC.filter { $0.routeKind == .directLeak }
            let hasDirectLeak = !directLeakConns.isEmpty
            let webrtcLeakConns = nonIPC.filter { $0.isWebRTCLeak }
            let hasWebRTCLeak = !webrtcLeakConns.isEmpty
            if hasDirectLeak {
                anyAppHasLeak = true
                aggLeakSpeed += (speedIn + speedOut)
            } else {
                aggSafeSpeed += (speedIn + speedOut)
            }

            var hist = historyByApp[appConfig.id] ?? []
            if uiVisible || speedIn > 0 || speedOut > 0 || hist.isEmpty || (hist.last?.bytesInPerSec ?? 0) > 0 || (hist.last?.bytesOutPerSec ?? 0) > 0 {
                hist.append(TrafficPoint(
                    timestamp: sampleTime,
                    bytesInPerSec: speedIn,
                    bytesOutPerSec: speedOut,
                    safeBytesPerSec: hasDirectLeak ? 0 : (speedIn + speedOut),
                    leakBytesPerSec: hasDirectLeak ? (speedIn + speedOut) : 0
                ))
                if hist.count > 60 {
                    hist.removeFirst(hist.count - 60)
                }
                historyByApp[appConfig.id] = hist
            }
            let tunWarnings = AppNetworkSnapshot.computeTunnelWarnings(
                requireExplicitProxy: appConfig.requireExplicitProxy,
                proxyPortOpen: health.proxyPortOpen,
                hasDirectLeak: hasDirectLeak,
                connections: nonIPC
            )
            let hasTunnelOnlyWarning = tunWarnings.tunOnly
            let hasPartialTunnelWarning = tunWarnings.partialTun

            let appResolvedProxy = appConfig.resolvedProxy(globalHost: health.detectedProxyHost, globalPort: health.detectedProxyPort)
            let appPortOpen: Bool = appConfig.hasCustomProxy
                ? (customPortStatus["\(appResolvedProxy.host):\(appResolvedProxy.port)"] ?? false)
                : hasChannel

            let appProbe = exitProbesByApp[appConfig.id] ?? (appConfig.id == "claude" ? claudeProbe : generalProbe)
            let geoViolation = (appPortOpen && appConfig.probeReflectsAppExit)
                ? NetworkClassifier.evaluateGeoFence(
                    expectedCountries: appConfig.expectedCountries,
                    expectedIPPrefix: appConfig.expectedIPPrefix,
                    actualIP: appProbe?.ip,
                    actualCountry: appProbe?.country
                )
                : nil
            let effectiveExpectedIPForApp = appConfig.hasCustomProxy ? "" : currentSettings.expectedExitIP
            let exitIPDrift = appPortOpen
                ? NetworkClassifier.evaluateExitIPDrift(
                    expectedExitIP: effectiveExpectedIPForApp,
                    lastStableIP: lastStableExitIPByApp[appConfig.id],
                    actualIP: appProbe?.ip,
                    actualCountry: appProbe?.country,
                    strictLockEnabled: appConfig.freezeOnExitIPChange
                )
                : nil

            let inReconnectGrace = lastProxyReconnectAt.map { sampleTime.timeIntervalSince($0) < 10 } ?? false
            let transientSuffix = inReconnectGrace ? "（重连窗口瞬时连接，建议复检确认）" : ""
            for leakConn in directLeakConns {
                let key = "\(appConfig.id)-\(leakConn.remoteIP)"
                if shouldEmitAlert(key: key, now: sampleTime) {
                    newLeakEvents += 1
                    detectedAlerts.append(LeakAlert(
                        timestamp: sampleTime,
                        appName: appConfig.name,
                        processName: leakConn.processName,
                        pid: leakConn.pid,
                        localEndpoint: leakConn.localEndpoint,
                        remoteEndpoint: leakConn.remoteEndpoint,
                        severity: leakConn.isWebRTCLeak ? "webrtc_leak" : "leak",
                        message: (leakConn.isWebRTCLeak
                            ? "\(appConfig.name) (\(leakConn.processName)) 发生 WebRTC/UDP 直连泄漏：\(leakConn.localEndpoint) → \(leakConn.remoteEndpoint)"
                            : "\(appConfig.name) (\(leakConn.processName)) 发生直连泄漏：\(leakConn.localEndpoint) → \(leakConn.remoteEndpoint)") + transientSuffix
                    ))
                }
            }

            if let geoMsg = geoViolation {
                let key = "geo-\(appConfig.id)-\(appProbe?.ip ?? "")"
                if shouldEmitAlert(key: key, now: sampleTime) {
                    detectedAlerts.append(LeakAlert(
                        timestamp: sampleTime,
                        appName: appConfig.name,
                        processName: "GeoFence",
                        pid: pids.first ?? 0,
                        localEndpoint: appProbe?.country ?? "?",
                        remoteEndpoint: appProbe?.ip ?? "-",
                        severity: "ip_mismatch",
                        message: "\(appConfig.name) 触发地理围栏告警：\(geoMsg)"
                    ))
                }
            }

            if let driftMsg = exitIPDrift {
                let key = "ipdrift-\(appConfig.id)-\(appProbe?.ip ?? "")"
                if shouldEmitAlert(key: key, now: sampleTime) {
                    detectedAlerts.append(LeakAlert(
                        timestamp: sampleTime,
                        appName: appConfig.name,
                        processName: "ExitIPLock",
                        pid: pids.first ?? 0,
                        localEndpoint: appProbe?.country ?? "?",
                        remoteEndpoint: appProbe?.ip ?? "-",
                        severity: "ip_mismatch",
                        message: "\(appConfig.name) 出口 IP 锁死告警：\(driftMsg)"
                    ))
                }
            }

            if isKillSwitchEffectivelyActive && appConfig.protectWithKillSwitch && !pids.isEmpty {
                let proxyMissing = appConfig.requireExplicitProxy && !appPortOpen && !nonIPC.isEmpty
                let geoTriggered = (geoViolation != nil && !nonIPC.isEmpty)
                let ipDriftTriggered = currentSettings.killSwitchOnExitIPDrift && appConfig.freezeOnExitIPChange && exitIPDrift != nil
                if hasDirectLeak || proxyMissing || geoTriggered || ipDriftTriggered {
                    let triggerReason: String = {
                        if hasDirectLeak {
                            return "检测到直连泄漏 (\(directLeakConns.first?.remoteEndpoint ?? "公网"))"
                        }
                        if let exitIPDrift, ipDriftTriggered {
                            return exitIPDrift
                        }
                        if let geoViolation {
                            return geoViolation
                        }
                        return "本地代理 \(appResolvedProxy.port) 已离线"
                    }()
                    if let ksAlert = enforceKillSwitch(
                        appConfig: appConfig,
                        pids: pids,
                        reason: triggerReason,
                        now: sampleTime,
                        action: currentSettings.killSwitchAction
                    ) {
                        detectedAlerts.append(ksAlert)
                    }
                }
            }

            if frozenApps[appConfig.id] != nil,
               currentSettings.autoResumeOnProxyRestore,
               appPortOpen,
               !hasDirectLeak,
               geoViolation == nil,
               (!currentSettings.killSwitchOnExitIPDrift || exitIPDrift == nil) {
                resumeFrozenApp(appId: appConfig.id)
            }

            if pids.isEmpty && frozenApps[appConfig.id] != nil {
                frozenApps.removeValue(forKey: appConfig.id)
            }

            newSnapshots.append(AppNetworkSnapshot(
                config: appConfig,
                isRunning: !pids.isEmpty,
                pids: pids,
                connections: nonIPC,
                localIPCConnections: ipc,
                totalBytesIn: totalIn,
                totalBytesOut: totalOut,
                speedInBps: speedIn,
                speedOutBps: speedOut,
                history: hist,
                primaryRoute: primaryRoute,
                hasDirectLeak: hasDirectLeak,
                hasWebRTCLeak: hasWebRTCLeak,
                hasTunnelOnlyWarning: hasTunnelOnlyWarning,
                hasPartialTunnelWarning: hasPartialTunnelWarning,
                isFrozen: frozenApps[appConfig.id] != nil,
                appExitProbe: appProbe,
                geoViolationMessage: geoViolation,
                exitIPDriftMessage: exitIPDrift
            ))
        }

        newSnapshots.sort { lhs, rhs in
            if lhs.config.isPriority != rhs.config.isPriority { return lhs.config.isPriority }
            if lhs.hasDirectLeak != rhs.hasDirectLeak { return lhs.hasDirectLeak }
            let lhsHasDriftOrGeo = (lhs.geoViolationMessage != nil || lhs.exitIPDriftMessage != nil)
            let rhsHasDriftOrGeo = (rhs.geoViolationMessage != nil || rhs.exitIPDriftMessage != nil)
            if lhsHasDriftOrGeo != rhsHasDriftOrGeo {
                return lhsHasDriftOrGeo
            }
            if lhs.isFrozen != rhs.isFrozen { return lhs.isFrozen }
            if lhs.isRunning != rhs.isRunning { return lhs.isRunning }
            return lhs.config.name < rhs.config.name
        }

        if uiVisible || aggSpeedIn > 0 || aggSpeedOut > 0 || globalHistoryBuffer.isEmpty || (globalHistoryBuffer.last?.bytesInPerSec ?? 0) > 0 || (globalHistoryBuffer.last?.bytesOutPerSec ?? 0) > 0 {
            globalHistoryBuffer.append(TrafficPoint(
                timestamp: sampleTime,
                bytesInPerSec: aggSpeedIn,
                bytesOutPerSec: aggSpeedOut,
                safeBytesPerSec: aggSafeSpeed,
                leakBytesPerSec: aggLeakSpeed
            ))
            if globalHistoryBuffer.count > 60 {
                globalHistoryBuffer.removeFirst(globalHistoryBuffer.count - 60)
            }
            if uiVisible {
                globalHistory = globalHistoryBuffer
            }
        }

        if prevSampleTime != nil {
            StatsStore.recordSample(
                in: &dailyStatsBuffer,
                date: sampleTime,
                deltaInByApp: deltaInByApp,
                deltaOutByApp: deltaOutByApp,
                appNames: appNamesMap,
                activeSessionIds: activeSessionIds,
                hasLeak: anyAppHasLeak,
                leakEventsCount: newLeakEvents,
                durationSeconds: dt
            )
            if uiVisible {
                dailyStats = dailyStatsBuffer
            }
            if sampleTime.timeIntervalSince(lastStatsFlush) >= 30 {
                StatsStore.save(dailyStatsBuffer)
                lastStatsFlush = sampleTime
            }
        }

        let sortedSessions = sessionMap.values.sorted {
            if $0.isActive != $1.isActive { return $0.isActive }
            return $0.lastSeen > $1.lastSeen
        }
        let finalSessions: [NetworkSessionRecord]
        if sortedSessions.count > 300 {
            let trimmed = Array(sortedSessions.prefix(300))
            sessionMap = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.id, $0) })
            finalSessions = trimmed
        } else {
            finalSessions = sortedSessions
        }
        if (uiVisible || finalSessions != sessions) && sessions != finalSessions {
            sessions = finalSessions
        }

        if didSampleNettop {
            prevPidBytes = nettopBytes
        }
        prevSampleTime = sampleTime
        if snapshots != newSnapshots {
            snapshots = newSnapshots
        }
        if uiVisible {
            lastUpdated = sampleTime
        }

        if !detectedAlerts.isEmpty {
            prependAlerts(detectedAlerts)
        }

        if didHotReloadConfig {
            Task {
                await runExitProbes()
                await runHealthAudit()
            }
        } else if healthReport == nil {
            await runHealthAudit()
        }

        if proxyTransitionedUp {
            if currentSettings.autoResumeOnProxyRestore && !frozenApps.isEmpty {
                resumeAllFrozenApps()
            }
            Task { await runSlowDiagnostics() }
        }
        syncGuardProxy()
    }

    func runSlowDiagnostics() async {
        await runExitProbes()

        // Session logs only need a minute-level refresh; the old code re-read
        // every recent transcript on the 15 s probe cadence.
        let now = Date()
        if now.timeIntervalSince(lastAISessionScanAt) >= AISessionLogScanner.defaultSessionScanInterval {
            lastAISessionScanAt = now
            let summary = await Task.detached(priority: .utility) {
                AISessionLogScanner.scan()
            }.value
            aiSessionSummary = summary
        }

        await runHealthAudit()
    }

    func runHealthAudit() async {
        let auditGen = settingsGeneration
        let s = settings
        let h = tunnelHealth
        let snaps = snapshots
        let probe = claudeProbe
        let wp = webRTCProbe
        let dp = dnsLeakProbe
        let eq = exitIPQuality
        let report = await Task.detached(priority: .utility) {
            HealthAuditEngine.runAudit(
                settings: s,
                tunnelHealth: h,
                snapshots: snaps,
                claudeProbe: probe,
                webRTCProbe: wp,
                dnsLeakProbe: dp,
                exitIPQuality: eq
            )
        }.value
        guard auditGen == settingsGeneration else { return }
        healthReport = report
    }

    func applyHealthFix(_ action: HealthFixAction) {
        switch action {
        case .bindClaudeCLI:
            let host = tunnelHealth.detectedProxyHost
            let port = tunnelHealth.detectedProxyPort
            _ = ConfigStore.toggleClaudeCLIProxyLock(enable: true, host: host, port: port)
            Task {
                await refreshSample()
                await runHealthAudit()
            }
        case .openFirewallSettings:
            if let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall") {
                NSWorkspace.shared.open(url)
            } else if let fallback = URL(string: "x-apple.systempreferences:com.apple.preference.security?Firewall") {
                NSWorkspace.shared.open(fallback)
            }
        case .openSystemProxySettings:
            if let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension?Proxies") {
                NSWorkspace.shared.open(url)
            } else if let fallback = URL(string: "x-apple.systempreferences:com.apple.preference.network?Proxies") {
                NSWorkspace.shared.open(fallback)
            }
        case .openSystemNetworkSettings:
            if let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") {
                NSWorkspace.shared.open(url)
            } else if let fallback = URL(string: "x-apple.systempreferences:com.apple.preference.network") {
                NSWorkspace.shared.open(fallback)
            }
        case .openSystemDateTimeSettings:
            if let url = URL(string: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension") {
                NSWorkspace.shared.open(url)
            } else if let fallback = URL(string: "x-apple.systempreferences:com.apple.preference.datetime") {
                NSWorkspace.shared.open(fallback)
            }
        case .launchDetectedProxyApp:
            if let app = RuleGenerator.preferredProxyApp(for: tunnelHealth) {
                NSWorkspace.shared.openApplication(
                    at: URL(fileURLWithPath: app.path),
                    configuration: NSWorkspace.OpenConfiguration(),
                    completionHandler: nil
                )
            }
        case .lockExitIP:
            lockCurrentExitAsBaseline()
        case .probeExitNow:
            Task {
                await runExitProbes()
                await runHealthAudit()
            }
        case .enableKillSwitch:
            var s = settings
            s.killSwitchEnabled = true
            updateSettings(s)
        case .openProxySettings, .openAppsSettings, .openKillSwitchSettings, .jumpToLeakSessions, .jumpToRules, .patchNoResolve:
            break
        }
    }

    func runKillSwitchDryRun() async {
        guard !isRunningDryRun else { return }
        isRunningDryRun = true
        defer { isRunningDryRun = false }
        let s = settings
        let h = tunnelHealth
        let report = await Task.detached(priority: .userInitiated) {
            HealthAuditEngine.runKillSwitchDryRun(settings: s, tunnelHealth: h)
        }.value
        dryRunReport = report
    }

    func runOneClickClaudeSetup() async {
        guard !isRunningClaudeSetup else { return }
        isRunningClaudeSetup = true
        defer { isRunningClaudeSetup = false }

        let h = tunnelHealth
        let current = settings
        let isPureTun = !h.proxyPortOpen && h.shadowrocketTunnelUp
        let hasChannel = h.proxyPortOpen || h.shadowrocketTunnelUp
        let probeData = await Task.detached(priority: .userInitiated) { () -> (ExitProbeResult?, ExitIPQuality?) in
            guard hasChannel else { return (nil, nil) }
            let pHost = isPureTun ? "" : h.detectedProxyHost
            let pPort = isPureTun ? 0 : h.detectedProxyPort
            let probe = SystemCollectors.probeExitIP(
                targetName: "Claude",
                url: "https://claude.ai/cdn-cgi/trace",
                proxyHost: pHost,
                proxyPort: pPort,
                expectedIP: current.expectedExitIP,
                expectedCountry: current.expectedExitCountry
            )
            let quality = SystemCollectors.probeExitIPQuality(
                proxyHost: pHost,
                proxyPort: pPort
            )
            return (probe, quality)
        }.value

        let (probe, quality) = probeData
        let probedIP = quality?.ip ?? probe?.ip ?? ""
        let probedCountry = (quality?.country.isEmpty == false ? quality?.country : probe?.country) ?? ""

        if quality?.isUnsupportedForClaude == true {
            claudeSetupFeedback = "⚠️ 当前出口 \(probedIP) (\(probedCountry)) 不支持 Claude，请先在代理软件切换至美/日/英/新静态 ISP 节点后再一键配置。"
            return
        }

        _ = ConfigBackup.snapshot(
            reason: "ui claude one-click setup",
            paths: [ConfigStore.configURL, ConfigBackup.claudeSettingsURL()]
        )

        var updated = settings
        if !h.proxyPortOpen && !updated.autoDetectProxy {
            updated.autoDetectProxy = true
        }
        updated.killSwitchEnabled = true
        if updated.killSwitchAction == .alertOnly {
            updated.killSwitchAction = .freezeSIGSTOP
        }
        updated.killSwitchOnExitIPDrift = true
        if updated.exitProbeIntervalSeconds > 10 {
            updated.exitProbeIntervalSeconds = 10
        }

        if let claudeIdx = updated.monitoredApps.firstIndex(where: { $0.id == "claude" }) {
            updated.monitoredApps[claudeIdx].enabled = true
            updated.monitoredApps[claudeIdx].isPriority = true
            updated.monitoredApps[claudeIdx].requireExplicitProxy = true
            updated.monitoredApps[claudeIdx].protectWithKillSwitch = true
            updated.monitoredApps[claudeIdx].freezeOnExitIPChange = true
            if updated.monitoredApps[claudeIdx].expectedCountries.isEmpty && !probedCountry.isEmpty {
                updated.monitoredApps[claudeIdx].expectedCountries = probedCountry
            }
        }

        if !probedIP.isEmpty {
            updated.expectedExitIP = probedIP
            updated.expectedExitCountry = probedCountry
        }

        if !isPureTun {
            _ = ConfigStore.toggleClaudeCLIProxyLock(
                enable: true,
                host: h.detectedProxyHost,
                port: h.detectedProxyPort
            )
        }
        updateSettings(updated)
        await refreshSample()
        await runExitProbes()
        await runHealthAudit()

        let modeDesc = isPureTun ? "锁IP+断网锁+纯TUN监控" : "锁IP+断网锁+CLI死绑"
        if let q = quality, q.isHostingDatacenter {
            claudeSetupFeedback = "✓ 已启用 Claude 防封保护（\(modeDesc)），但当前出口 \(q.ip) 疑似机房 IP（\(q.isp)），建议切换静态住宅/ISP 节点后点顶部「更新」锁定。"
        } else if !probedIP.isEmpty {
            let ispTag = quality.map { $0.isp.isEmpty ? $0.verdict : "\($0.isp) · \($0.verdict)" } ?? "静态基准"
            claudeSetupFeedback = "✓ 已完成 Claude 防封一键配置：锁定 \(probedIP) (\(probedCountry), \(ispTag)) + 换 IP 自动冻结\(isPureTun ? "" : " + CLI 死绑")。"
        } else {
            claudeSetupFeedback = "✓ 已启用断网保护、Claude 换 IP 锁\(isPureTun ? "" : "及 CLI 死绑")；连通代理后点顶部「锁IP」即可锁定静态出口。"
        }
    }

    func flushStats() {
        StatsStore.save(dailyStatsBuffer)
        lastStatsFlush = Date()
    }

    func resetStats() {
        dailyStatsBuffer.removeAll()
        dailyStats.removeAll()
        StatsStore.save([:])
    }

    private func enforceKillSwitch(
        appConfig: MonitoredAppConfig,
        pids: [Int32],
        reason: String,
        now: Date,
        action: KillSwitchAction
    ) -> LeakAlert? {
        switch action {
        case .freezeSIGSTOP:
            guard frozenApps[appConfig.id] == nil else { return nil }
            let affected = SystemCollectors.freezeProcesses(pids)
            guard !affected.isEmpty else { return nil }
            frozenApps[appConfig.id] = FrozenAppInfo(
                id: appConfig.id,
                appName: appConfig.name,
                pids: affected,
                frozenAt: now,
                reason: reason
            )
            return LeakAlert(
                timestamp: now,
                appName: appConfig.name,
                processName: "KillSwitch",
                pid: affected.first ?? 0,
                localEndpoint: "SIGSTOP",
                remoteEndpoint: reason,
                severity: "killswitch",
                message: "断网保护已冻结 \(appConfig.name)（\(affected.count)个进程）：\(reason)"
            )
        case .terminateSIGTERM:
            let key = "ks-term-\(appConfig.id)"
            guard shouldEmitAlert(key: key, now: now) else { return nil }
            let affected = SystemCollectors.terminateProcesses(pids)
            guard !affected.isEmpty else { return nil }
            return LeakAlert(
                timestamp: now,
                appName: appConfig.name,
                processName: "KillSwitch",
                pid: affected.first ?? 0,
                localEndpoint: "SIGTERM",
                remoteEndpoint: reason,
                severity: "killswitch",
                message: "断网保护已自动退出 \(appConfig.name)（\(affected.count)个进程）：\(reason)"
            )
        case .alertOnly:
            let key = "ks-alert-\(appConfig.id)"
            guard shouldEmitAlert(key: key, now: now) else { return nil }
            return LeakAlert(
                timestamp: now,
                appName: appConfig.name,
                processName: "KillSwitch",
                pid: pids.first ?? 0,
                localEndpoint: "AlertOnly",
                remoteEndpoint: reason,
                severity: "killswitch",
                message: "断网保护警告（\(appConfig.name)）：\(reason)"
            )
        }
    }

    func resumeFrozenApp(appId: String) {
        guard let info = frozenApps.removeValue(forKey: appId) else { return }
        _ = SystemCollectors.resumeProcesses(info.pids)
        Task { await refreshSample() }
    }

    func resumeAllFrozenApps() {
        let all = Array(frozenApps.values)
        frozenApps.removeAll()
        for info in all {
            _ = SystemCollectors.resumeProcesses(info.pids)
        }
        Task { await refreshSample() }
    }

    func relaxAppRouteGuard(appId: String) {
        var s = settings
        guard let idx = s.monitoredApps.firstIndex(where: { $0.id == appId }) else { return }
        _ = ConfigBackup.snapshot(reason: "relax app route \(appId)", paths: [ConfigStore.configURL])
        s.monitoredApps[idx].expectedCountries = ""
        s.monitoredApps[idx].expectedIPPrefix = ""
        s.monitoredApps[idx].freezeOnExitIPChange = false
        updateSettings(s)
        resumeFrozenApp(appId: appId)
        Task { await runExitProbes() }
    }

    func updateAppRoutePolicy(appId: String, policyName: String, countries: String, unlockIP: Bool) {
        var s = settings
        guard let idx = s.monitoredApps.firstIndex(where: { $0.id == appId }) else { return }
        _ = ConfigBackup.snapshot(reason: "update app route \(appId)", paths: [ConfigStore.configURL])
        s.monitoredApps[idx].customPolicyName = policyName.trimmingCharacters(in: .whitespacesAndNewlines)
        s.monitoredApps[idx].expectedCountries = countries.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if unlockIP {
            s.monitoredApps[idx].freezeOnExitIPChange = false
        }
        updateSettings(s)
        resumeFrozenApp(appId: appId)
        Task { await runExitProbes() }
    }

    @discardableResult
    func resetAppRouteToDefault(appId: String) -> (format: RuleClientFormat, rules: String) {
        var s = settings
        if let idx = s.monitoredApps.firstIndex(where: { $0.id == appId }) {
            _ = ConfigBackup.snapshot(reason: "reset app route \(appId)", paths: [ConfigStore.configURL])
            s.monitoredApps[idx].customPolicyName = ""
            s.monitoredApps[idx].customProxyHost = ""
            s.monitoredApps[idx].customProxyPort = 0
            s.monitoredApps[idx].expectedCountries = ""
            s.monitoredApps[idx].expectedIPPrefix = ""
            s.monitoredApps[idx].freezeOnExitIPChange = false
            updateSettings(s)
            resumeFrozenApp(appId: appId)
            Task { await runExitProbes() }
        }
        let format = RuleGenerator.detectedClientFormat(proxySource: tunnelHealth.detectedProxySource)
        let sp = RuleGenerator.perServicePolicies(from: s)
        let custom = RuleGenerator.customApps(from: s)
        let generated = RuleGenerator.generate(
            format: format,
            services: Set(RuleServiceGroup.allCases),
            policyName: "PROXY",
            perServicePolicies: sp,
            customApps: custom
        )
        return (format, generated)
    }

    private struct ExitProbeKey: Hashable, Sendable {
        let host: String
        let port: Int
        let url: String
    }

    func runExitProbes() async {
        if isProbing {
            pendingExitProbeAfterCurrent = true
            await withCheckedContinuation { cont in
                probeWaiters.append(cont)
            }
            return
        }
        isProbing = true
        defer {
            isProbing = false
            pendingExitProbeAfterCurrent = false
            let waiters = probeWaiters
            probeWaiters.removeAll()
            for w in waiters {
                w.resume()
            }
        }

        repeat {
            pendingExitProbeAfterCurrent = false
            await performSingleExitProbePass()
        } while pendingExitProbeAfterCurrent
    }

    private func performSingleExitProbePass() async {
        let probeGen = settingsGeneration
        let s = settings
        let hasChannel = tunnelHealth.proxyPortOpen || tunnelHealth.shadowrocketTunnelUp
        guard hasChannel || s.monitoredApps.contains(where: { $0.enabled && $0.hasCustomProxy }) else {
            return
        }
        let isPureTun = !tunnelHealth.proxyPortOpen && tunnelHealth.shadowrocketTunnelUp
        let activeHost = isPureTun ? "" : (tunnelHealth.detectedProxyHost.isEmpty ? s.proxyHost : tunnelHealth.detectedProxyHost)
        let activePort = isPureTun ? 0 : (tunnelHealth.detectedProxyPort > 0 ? tunnelHealth.detectedProxyPort : s.proxyPort)

        let globalClaudeKey = ExitProbeKey(host: activeHost, port: activePort, url: "https://claude.ai/cdn-cgi/trace")
        let globalGeneralKey = ExitProbeKey(host: activeHost, port: activePort, url: "https://1.1.1.1/cdn-cgi/trace")

        var keysToProbe: Set<ExitProbeKey> = [globalClaudeKey, globalGeneralKey]
        for app in s.monitoredApps where app.enabled {
            let trimmed = app.probeURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasCustomProbeURL = !trimmed.isEmpty && trimmed != "https://1.1.1.1/cdn-cgi/trace"
            guard app.hasGeoFenceRule
                || app.freezeOnExitIPChange
                || app.hasCustomProxy
                || !app.customPolicyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || hasCustomProbeURL else { continue }
            let rawURL = trimmed.isEmpty ? "https://1.1.1.1/cdn-cgi/trace" : trimmed
            let url = rawURL.contains("://") ? rawURL : "https://\(rawURL)"
            let proxy = app.resolvedProxy(globalHost: activeHost, globalPort: activePort)
            keysToProbe.insert(ExitProbeKey(host: proxy.host, port: proxy.port, url: url))
        }

        let probeResultsByKey = await Task.detached(priority: .utility) { () -> [ExitProbeKey: ExitProbeResult] in
            var results: [ExitProbeKey: ExitProbeResult] = [:]
            await withTaskGroup(of: (ExitProbeKey, ExitProbeResult).self) { group in
                for key in keysToProbe {
                    group.addTask {
                        let isGlobalClaude = (key == globalClaudeKey)
                        let res = SystemCollectors.probeExitIP(
                            targetName: key.url,
                            url: key.url,
                            proxyHost: key.host,
                            proxyPort: key.port,
                            expectedIP: isGlobalClaude ? s.expectedExitIP : nil,
                            expectedCountry: isGlobalClaude ? s.expectedExitCountry : nil
                        )
                        return (key, res)
                    }
                }
                for await (key, res) in group {
                    results[key] = res
                }
            }
            return results
        }.value

        guard probeGen == settingsGeneration else {
            pendingExitProbeAfterCurrent = true
            return
        }

        let cProbe = probeResultsByKey[globalClaudeKey]
        let gProbe = probeResultsByKey[globalGeneralKey]
        claudeProbe = cProbe
        generalProbe = gProbe

        var appMap: [String: ExitProbeResult] = [:]
        for app in s.monitoredApps where app.enabled {
            let trimmed = app.probeURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawURL = trimmed.isEmpty ? "https://1.1.1.1/cdn-cgi/trace" : trimmed
            let url = rawURL.contains("://") ? rawURL : "https://\(rawURL)"
            let proxy = app.resolvedProxy(globalHost: activeHost, globalPort: activePort)
            let key = ExitProbeKey(host: proxy.host, port: proxy.port, url: url)
            let resolved = probeResultsByKey[key] ?? (app.hasCustomProxy ? nil : gProbe)
            if let r = resolved {
                appMap[app.id] = r
                if let ip = r.ip, !ip.isEmpty, lastStableExitIPByApp[app.id] == nil {
                    lastStableExitIPByApp[app.id] = ip
                }
            }
        }
        exitProbesByApp = appMap

        var knownProxyIPs = Set(appMap.values.compactMap(\.ip).filter { !$0.isEmpty })
        if let cip = cProbe?.ip, !cip.isEmpty { knownProxyIPs.insert(cip) }
        if let gip = gProbe?.ip, !gip.isEmpty { knownProxyIPs.insert(gip) }
        if !s.expectedExitIP.isEmpty { knownProxyIPs.insert(s.expectedExitIP) }
        let finalKnownProxyIPs = knownProxyIPs
        let activeWebRTCLeakApps = snapshots.filter(\.hasWebRTCLeak).map(\.config.name)
        let probeHostForNet = isPureTun ? "" : activeHost
        let probePortForNet = isPureTun ? 0 : activePort
        let exitCountryHint = cProbe?.country ?? gProbe?.country
        let currentExitIP = cProbe?.ip ?? gProbe?.ip
        let needQualityRefresh = hasChannel && (exitIPQuality == nil || (currentExitIP != nil && exitIPQuality?.ip != currentExitIP))
        let existingQuality = exitIPQuality

        let (wpResult, dnsResult, qualityResult) = await Task.detached(priority: .utility) {
            async let wpTask = SystemCollectors.probeWebRTCLeak(
                knownProxyExitIPs: finalKnownProxyIPs,
                activeWebRTCLeakApps: activeWebRTCLeakApps
            )
            async let dnsTask: DNSLeakProbeResult? = hasChannel
                ? SystemCollectors.probeDNSLeak(proxyHost: probeHostForNet, proxyPort: probePortForNet, exitCountry: exitCountryHint)
                : nil
            async let qualityTask: ExitIPQuality? = needQualityRefresh
                ? SystemCollectors.probeExitIPQuality(proxyHost: probeHostForNet, proxyPort: probePortForNet)
                : existingQuality
            return await (wpTask, dnsTask, qualityTask)
        }.value

        guard probeGen == settingsGeneration else {
            pendingExitProbeAfterCurrent = true
            return
        }

        webRTCProbe = wpResult
        if let dnsResult {
            dnsLeakProbe = dnsResult
        }
        if let qualityResult {
            exitIPQuality = qualityResult
        }
        if wpResult.status == .leaked {
            let wKey = "webrtc-\(wpResult.stunExposedIP ?? activeWebRTCLeakApps.joined(separator: ","))"
            if shouldEmitAlert(key: wKey, now: Date()) {
                prependAlerts([
                    LeakAlert(
                        appName: "WebRTC 泄漏",
                        processName: "STUNProbe",
                        pid: 0,
                        localEndpoint: wpResult.stunServer ?? "UDP",
                        remoteEndpoint: wpResult.stunExposedIP ?? "-",
                        severity: "webrtc_leak",
                        message: wpResult.detail
                    )
                ])
            }
        }

        if let ms = cProbe?.latencyMs ?? gProbe?.latencyMs {
            StatsStore.recordProbeLatency(in: &dailyStatsBuffer, latencyMs: ms)
            if isUIVisible {
                dailyStats = dailyStatsBuffer
            }
        }

        if (tunnelHealth.proxyPortOpen || tunnelHealth.shadowrocketTunnelUp), let actualIP = cProbe?.ip, !actualIP.isEmpty {
            if let prev = lastObservedGlobalExitIP, prev != actualIP {
                let key = "ipchange-\(prev)-\(actualIP)"
                if shouldEmitAlert(key: key, now: Date()) {
                    prependAlerts([
                        LeakAlert(
                            appName: "出口变动",
                            processName: "ExitProbe",
                            pid: 0,
                            localEndpoint: "\(activeHost):\(activePort)",
                            remoteEndpoint: actualIP,
                            severity: "ip_mismatch",
                            message: "出口 IP 发生变动：\(prev) → \(actualIP) (\(cProbe?.country ?? "?"))"
                        )
                    ])
                }
            }
            lastObservedGlobalExitIP = actualIP

            if cProbe?.matchesExpected == false {
                let key = "ip_mismatch-\(actualIP)"
                if shouldEmitAlert(key: key, now: Date()) {
                    prependAlerts([
                        LeakAlert(
                            appName: "出口校验",
                            processName: "ExitProbe",
                            pid: 0,
                            localEndpoint: "\(activeHost):\(activePort)",
                            remoteEndpoint: actualIP,
                            severity: "ip_mismatch",
                            message: "出口 IP 偏离预期：当前为 \(actualIP) (\(cProbe?.country ?? "?"))，预期 \(s.expectedExitIP) (\(s.expectedExitCountry))"
                        )
                    ])
                }
            }
        }

        if let cProbe, let ip = cProbe.ip, !ip.isEmpty {
            let claudeCfg = s.monitoredApps.first(where: { $0.id == "claude" })
            let expCountries = (claudeCfg?.expectedCountries.isEmpty == false ? claudeCfg?.expectedCountries : nil) ?? s.expectedExitCountry
            let geoErr = NetworkClassifier.evaluateGeoFence(
                expectedCountries: expCountries,
                expectedIPPrefix: claudeCfg?.expectedIPPrefix ?? "",
                actualIP: ip,
                actualCountry: cProbe.country
            )
            let driftErr = NetworkClassifier.evaluateExitIPDrift(
                expectedExitIP: s.expectedExitIP,
                lastStableIP: lastStableExitIPByApp["claude"],
                actualIP: ip,
                actualCountry: cProbe.country,
                strictLockEnabled: (claudeCfg?.freezeOnExitIPChange ?? false) || s.killSwitchOnExitIPDrift
            )
            if let reason = driftErr ?? geoErr {
                guardProxyServer.invalidateCache(reason: reason)
                _ = guardProxyServer.killActiveProtectedTunnels(reason: reason)
            }
        }

        await refreshSample()
    }

    func lockCurrentExitAsBaseline() {
        guard let probe = claudeProbe ?? generalProbe, let ip = probe.ip, !ip.isEmpty else { return }
        for app in settings.monitoredApps {
            lastStableExitIPByApp[app.id] = exitProbesByApp[app.id]?.ip ?? ip
        }
        lastObservedGlobalExitIP = ip
        var s = settings
        s.expectedExitIP = ip
        s.expectedExitCountry = probe.country ?? ""
        updateSettings(s)
        resumeAllFrozenApps()
    }

    func acceptCurrentExitIPAndResume() {
        if let globalIP = claudeProbe?.ip ?? generalProbe?.ip, !globalIP.isEmpty {
            lastObservedGlobalExitIP = globalIP
            for app in settings.monitoredApps {
                lastStableExitIPByApp[app.id] = exitProbesByApp[app.id]?.ip ?? globalIP
            }
            if !settings.expectedExitIP.isEmpty {
                var s = settings
                s.expectedExitIP = globalIP
                s.expectedExitCountry = (claudeProbe ?? generalProbe)?.country ?? s.expectedExitCountry
                updateSettings(s)
            }
        }
        resumeAllFrozenApps()
    }

    func clearExitBaseline() {
        var s = settings
        s.expectedExitIP = ""
        s.expectedExitCountry = ""
        updateSettings(s)
    }

    private func shouldEmitAlert(key: String, now: Date) -> Bool {
        if let last = lastAlertCooldown[key], now.timeIntervalSince(last) < 60 {
            return false
        }
        lastAlertCooldown[key] = now
        return true
    }

    private func prependAlerts(_ newAlerts: [LeakAlert]) {
        alerts = Array((newAlerts + alerts).prefix(100))
        if settings.enableLeakNotifications, Bundle.main.bundleIdentifier != nil {
            for alert in newAlerts {
                let content = UNMutableNotificationContent()
                switch alert.severity {
                case "leak": content.title = L10n.t("🚨 AI 直连泄漏告警")
                case "webrtc_leak": content.title = L10n.t("📡 WebRTC / UDP 泄漏告警")
                case "killswitch": content.title = L10n.t("🛡️ 断网保护已触发")
                default: content.title = L10n.t("⚠️ AI 出口异常")
                }
                content.body = L10n.t(alert.message)
                content.sound = .default
                let req = UNNotificationRequest(identifier: alert.id.uuidString, content: content, trigger: nil)
                UNUserNotificationCenter.current().add(req)
            }
        }
    }

    func clearAlerts() {
        alerts.removeAll()
        lastAlertCooldown.removeAll()
    }

    var overallStatus: OverallStatus {
        let hasChannel = tunnelHealth.proxyPortOpen || tunnelHealth.shadowrocketTunnelUp
        if snapshots.contains(where: { $0.hasDirectLeak || $0.hasWebRTCLeak || $0.geoViolationMessage != nil || $0.exitIPDriftMessage != nil }) {
            return .leak
        }
        if hasChannel, claudeProbe?.matchesExpected == false {
            return .leak
        }
        if !frozenApps.isEmpty || !hasChannel || webRTCProbe?.status == .leaked || snapshots.contains(where: { $0.hasTunnelOnlyWarning || $0.hasPartialTunnelWarning }) {
            return .warning
        }
        return .safe
    }

    var totalSpeedInBps: Double {
        snapshots.reduce(0) { $0 + $1.speedInBps }
    }

    var totalSpeedOutBps: Double {
        snapshots.reduce(0) { $0 + $1.speedOutBps }
    }

    var totalSessionBytes: UInt64 {
        snapshots.reduce(0) { $0 + $1.totalBytesIn + $1.totalBytesOut }
    }

    var peakTotalSpeedBps: Double {
        globalHistory.map { $0.bytesInPerSec + $0.bytesOutPerSec }.max() ?? 0
    }

    var latestSafeSpeedBps: Double {
        globalHistory.last?.safeBytesPerSec ?? 0
    }

    var latestLeakSpeedBps: Double {
        globalHistory.last?.leakBytesPerSec ?? 0
    }

    var isKillSwitchPaused: Bool {
        guard let until = killSwitchPausedUntil else { return false }
        return until > Date()
    }

    var isKillSwitchEffectivelyActive: Bool {
        settings.killSwitchEnabled && !isKillSwitchPaused
    }

    var killSwitchPauseRemainingText: String? {
        guard isKillSwitchPaused else { return nil }
        let sec = max(0, killSwitchPauseRemainingSec)
        return String(format: "%02d:%02d", sec / 60, sec % 60)
    }

    func pauseKillSwitch(minutes: Int) {
        let clamped = max(1, minutes)
        let targetDate = Date().addingTimeInterval(Double(clamped * 60))
        killSwitchPausedUntil = targetDate
        killSwitchPauseRemainingSec = clamped * 60
        resumeAllFrozenApps()
        syncGuardProxy()

        pauseCountdownTask?.cancel()
        pauseCountdownTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                guard let until = self.killSwitchPausedUntil else { break }
                let remaining = Int(ceil(until.timeIntervalSinceNow))
                if remaining <= 0 {
                    self.killSwitchPausedUntil = nil
                    self.killSwitchPauseRemainingSec = 0
                    self.syncGuardProxy()
                    await self.runExitProbes()
                    await self.refreshSample()
                    break
                }
                self.killSwitchPauseRemainingSec = remaining
            }
        }
    }

    func resumeKillSwitchImmediately() {
        pauseCountdownTask?.cancel()
        pauseCountdownTask = nil
        killSwitchPausedUntil = nil
        killSwitchPauseRemainingSec = 0
        syncGuardProxy()
        Task {
            await self.refreshSample()
            await self.runExitProbes()
        }
    }

    func triggerWakeOrNetworkGuard(reason: String) {
        SystemCollectors.invalidateNetworkCaches()
        guardProxyServer.invalidateCache(reason: reason)
        wakeEscortTask?.cancel()
        isGuardEscorting = true
        networkGuardNotice = "\(reason) · 高频核验代理与出口中..."

        wakeEscortTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            await self.refreshSample()

            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard !Task.isCancelled else { return }
            await self.refreshSample()
            await self.runExitProbes()

            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await self.refreshSample()
            await self.runHealthAudit()

            self.isGuardEscorting = false
            let summary = self.tunnelHealth.proxyPortOpen
                ? "\(reason)完成 · 代理通道正常"
                : "\(reason)完成 · 未检测到本地代理"
            self.networkGuardNotice = summary

            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            if self.networkGuardNotice == summary {
                self.networkGuardNotice = nil
            }
        }
    }

    func triggerQuickReverify() {
        if tunnelHealth.proxyPortOpen,
           settings.autoResumeOnProxyRestore,
           !frozenApps.isEmpty,
           !snapshots.contains(where: \.hasDirectLeak) {
            resumeAllFrozenApps()
        }
        triggerWakeOrNetworkGuard(reason: "手动复检")
    }

    var menuBarLabelText: String {
        if !frozenApps.isEmpty {
            return "FROZEN"
        }
        if overallStatus == .leak {
            return "LEAK!"
        }

        let hasChannel = tunnelHealth.proxyPortOpen || tunnelHealth.shadowrocketTunnelUp
        let country: String = {
            if !hasChannel { return "OFF" }
            return claudeProbe?.country ?? generalProbe?.country ?? (settings.expectedExitCountry.isEmpty ? "OK" : settings.expectedExitCountry)
        }()

        switch settings.menuBarDisplayMode {
        case .protectedGlobe, .spinningGlobe:
            return !hasChannel ? "OFF" : ""
        case .globeWithUpDown:
            if !hasChannel { return "OFF" }
            return "↑\(ByteFormatter.compactSpeed(totalSpeedOutBps)) ↓\(ByteFormatter.compactSpeed(totalSpeedInBps))"
        case .globeWithCountry:
            return country
        case .spinningGlobeWithSpeed:
            if !hasChannel { return "OFF" }
            return "\(country) · ↓\(ByteFormatter.compactSpeed(totalSpeedInBps))"
        }
    }

    // MARK: - Pre-flight Local Guard Proxy Control

    func syncGuardProxy() {
        let s = settings
        let h = tunnelHealth
        let claudeCfg = s.monitoredApps.first(where: { $0.id == "claude" })
        let resolved = claudeCfg?.resolvedProxy(globalHost: h.detectedProxyHost, globalPort: h.detectedProxyPort)
            ?? (h.detectedProxyHost, h.detectedProxyPort)
        let desiredPort = (s.guardProxyPort >= 1024 && s.guardProxyPort <= 65535) ? s.guardProxyPort : 18999
        let expCountries = !(claudeCfg?.expectedCountries.isEmpty ?? true)
            ? (claudeCfg?.expectedCountries ?? "")
            : s.expectedExitCountry
        let ttl = min(30.0, max(0.5, s.guardProxyCacheTTLSeconds > 0 ? s.guardProxyCacheTTLSeconds : 3.0))

        guardProxyServer.updateConfig(GuardProxyConfig(
            listenPort: desiredPort,
            upstreamHost: resolved.0,
            upstreamPort: resolved.1,
            upstreamOpen: h.proxyPortOpen,
            expectedCountries: expCountries,
            expectedIPPrefix: claudeCfg?.expectedIPPrefix ?? "",
            expectedExitIP: s.expectedExitIP,
            baselineExitIP: lastStableExitIPByApp["claude"] ?? "",
            enforceIPDrift: (claudeCfg?.freezeOnExitIPChange ?? false) || s.killSwitchOnExitIPDrift,
            killSwitchPausedUntil: killSwitchPausedUntil,
            cacheTTLSeconds: s.guardProxyStrictNoCache ? 0.0 : ttl,
            strictNoCache: s.guardProxyStrictNoCache
        ))

        let currentStatus = guardProxyServer.status()
        if s.guardProxyEnabled {
            if !currentStatus.running || runningGuardPort != desiredPort {
                do {
                    runningGuardPort = try guardProxyServer.start(port: desiredPort)
                } catch {
                    runningGuardPort = 0
                }
            }
        } else if currentStatus.running {
            guardProxyServer.stop()
            runningGuardPort = 0
        }
        guardProxyStatus = guardProxyServer.status()
    }

    func setGuardProxyEnabled(_ enabled: Bool) {
        var s = settings
        s.guardProxyEnabled = enabled
        updateSettings(s)
        syncGuardProxy()
    }

    func setGuardProxyFailClosedOnQuit(_ failClosed: Bool) {
        var s = settings
        s.guardProxyFailClosedOnQuit = failClosed
        updateSettings(s)
    }

    func setGuardProxyStrictNoCache(_ strict: Bool) {
        var s = settings
        s.guardProxyStrictNoCache = strict
        updateSettings(s)
        if strict {
            guardProxyServer.invalidateCache(reason: "strict-no-cache")
        }
        syncGuardProxy()
    }

    func setAppRequireExplicitProxy(appId: String, enabled: Bool) {
        _ = ConfigBackup.snapshot(reason: "toggle requireExplicitProxy for \(appId)", paths: [ConfigStore.configURL])
        var s = settings
        if let idx = s.monitoredApps.firstIndex(where: { $0.id == appId }) {
            s.monitoredApps[idx].requireExplicitProxy = enabled
            updateSettings(s)
        }
    }

    @discardableResult
    func launchClaudeDesktopViaGuardProxy() -> Bool {
        let gPort = (settings.guardProxyPort >= 1024 && settings.guardProxyPort <= 65535) ? settings.guardProxyPort : 18999
        if !settings.guardProxyEnabled || !guardProxyServer.status().running {
            setGuardProxyEnabled(true)
        }
        guard guardProxyServer.status().running else {
            claudeGateBindFeedback = "安全闸门未就绪，无法启动 Claude 桌面版"
            return false
        }
        let configuredPath = settings.monitoredApps.first(where: { $0.id == "claude" })?.bundlePath
        let candidates = [configuredPath, "/Applications/Claude.app"].compactMap { $0 }
        guard let targetBundle = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            claudeGateBindFeedback = "未在本机找到 Claude.app（仅使用终端 CLI 可忽略）"
            return false
        }
        SystemCollectors.safeLaunchApp(bundlePath: targetBundle, proxyHost: "127.0.0.1", proxyPort: gPort, scheme: "http")
        claudeGateBindFeedback = "已通过闸门 127.0.0.1:\(gPort) 重启 Claude 桌面版，发一条消息即可看到放行计数增长"
        return true
    }

    @discardableResult
    func bindClaudeToGuardProxy(_ bind: Bool) -> String {
        let gPort = (settings.guardProxyPort >= 1024 && settings.guardProxyPort <= 65535) ? settings.guardProxyPort : 18999
        let feedback: String
        if bind {
            if !settings.guardProxyEnabled || !guardProxyServer.status().running {
                setGuardProxyEnabled(true)
            }
            guard guardProxyServer.status().running else {
                let err = guardProxyServer.status().lastError
                let msg = "安全闸门未能启动：\(err.isEmpty ? "端口绑定失败" : err)"
                claudeGateBindFeedback = msg
                return msg
            }
            _ = ConfigBackup.snapshot(reason: "bind claude to guard proxy", paths: [ConfigBackup.claudeSettingsURL()])
            switch ConfigStore.toggleClaudeCLIProxyLock(enable: true, host: "127.0.0.1", port: gPort) {
            case .success(let msg):
                feedback = "\(msg)（事前 0 漏网）"
            case .failure(let err):
                feedback = "写入 ~/.claude/settings.json 失败: \(err.localizedDescription)"
            }
        } else {
            _ = ConfigBackup.snapshot(reason: "unbind claude from guard proxy", paths: [ConfigBackup.claudeSettingsURL()])
            if tunnelHealth.detectedProxyPort > 0 && tunnelHealth.detectedProxyPort != gPort {
                switch ConfigStore.toggleClaudeCLIProxyLock(enable: true, host: tunnelHealth.detectedProxyHost, port: tunnelHealth.detectedProxyPort) {
                case .success(let msg): feedback = msg
                case .failure(let err): feedback = "恢复上游代理失败: \(err.localizedDescription)"
                }
            } else {
                switch ConfigStore.toggleClaudeCLIProxyLock(enable: false, host: "", port: 0) {
                case .success(let msg): feedback = msg
                case .failure(let err): feedback = "解除绑定失败: \(err.localizedDescription)"
                }
            }
        }
        claudeGateBindFeedback = feedback
        Task {
            await refreshSample()
            await runHealthAudit()
        }
        return feedback
    }

    func runGuardProxyDrill() async -> GuardProxyDrillResult {
        let server = guardProxyServer
        let res = await Task.detached(priority: .userInitiated) {
            server.runDrill()
        }.value
        guardDrillResult = res
        guardProxyStatus = guardProxyServer.status()
        return res
    }

    func shutdownGuardProxy() {
        let shouldRestoreUpstream = !settings.guardProxyFailClosedOnQuit
            && tunnelHealth.claudeBoundToGuardProxy
            && tunnelHealth.detectedProxyPort > 0
            && tunnelHealth.detectedProxyPort != settings.guardProxyPort
        guardProxyServer.stop()
        runningGuardPort = 0
        if shouldRestoreUpstream {
            let upHost = tunnelHealth.detectedProxyHost.isEmpty ? "127.0.0.1" : tunnelHealth.detectedProxyHost
            _ = ConfigStore.toggleClaudeCLIProxyLock(enable: true, host: upHost, port: tunnelHealth.detectedProxyPort)
        }
        guardProxyStatus = guardProxyServer.status()
    }

    private func handleGuardProxyBlock(_ event: GuardProxyBlockEvent) {
        let msg = "安全闸门事前已阻断 \(event.host)：\(event.reason)（0 字节外泄，已切断 \(event.killedTunnels) 条活跃通道）"
        var toAdd: [LeakAlert] = [
            LeakAlert(
                timestamp: event.at,
                appName: "Claude",
                processName: "GuardGate",
                pid: 0,
                localEndpoint: ":\(settings.guardProxyPort)",
                remoteEndpoint: event.host,
                severity: "ip_mismatch",
                message: msg
            )
        ]

        if isKillSwitchEffectivelyActive,
           let claudeCfg = settings.monitoredApps.first(where: { $0.id == "claude" && $0.enabled && $0.protectWithKillSwitch }),
           let claudeSnap = snapshots.first(where: { $0.id == "claude" }),
           !claudeSnap.pids.isEmpty {
            if let ksAlert = enforceKillSwitch(
                appConfig: claudeCfg,
                pids: claudeSnap.pids,
                reason: "安全闸门事前拦截: \(event.reason)",
                now: event.at,
                action: settings.killSwitchAction
            ) {
                toAdd.insert(ksAlert, at: 0)
            }
        }
        prependAlerts(toAdd)
        guardProxyStatus = guardProxyServer.status()
    }

    private func pollControllerNodeChangeForGuardProxy() async {
        let snap = await ProxyControllerClient.listGroups()
        guard snap.available, !snap.groups.isEmpty else { return }

        var changedDesc: String? = nil
        for g in snap.groups where g.canSwitch {
            if let prev = lastControllerNowByGroup[g.name], !prev.isEmpty, prev != g.now {
                changedDesc = "\(g.name): \(prev) → \(g.now)"
            }
            lastControllerNowByGroup[g.name] = g.now
        }
        if let changedDesc {
            guardProxyServer.invalidateCache(reason: changedDesc)
            _ = guardProxyServer.killActiveProtectedTunnels(reason: "代理节点切换: \(changedDesc)")
            guardProxyStatus = guardProxyServer.status()
            networkGuardNotice = "检测到代理策略组切换 (\(changedDesc))，已立即失效闸门缓存并切断旧连接"
            await runExitProbes()
        }
    }
}
