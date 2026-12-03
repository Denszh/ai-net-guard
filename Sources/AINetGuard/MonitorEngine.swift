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
    @Published var aiSessionSummary: AISessionSummary = .empty
    @Published var globeFrameIndex: Int = 2
    @Published var lastUpdated: Date = Date()
    @Published var isProbing: Bool = false
    @Published var killSwitchPausedUntil: Date? = nil
    @Published var killSwitchPauseRemainingSec: Int = 0
    @Published var isGuardEscorting: Bool = false
    @Published var networkGuardNotice: String? = nil
    @Published var webRTCProbe: WebRTCProbeResult? = nil

    private var prevPidBytes: [Int32: (bytesIn: UInt64, bytesOut: UInt64)] = [:]
    private var prevSampleTime: Date?
    private var lastStatsFlush: Date = Date()
    private var historyByApp: [String: [TrafficPoint]] = [:]
    private var sessionMap: [String: NetworkSessionRecord] = [:]
    private var lastAlertCooldown: [String: Date] = [:]
    private var wasProxyOpen: Bool = false
    private var lastProxyReconnectAt: Date? = nil
    private var lastKnownConfigModDate: Date?
    private var lastStableExitIPByApp: [String: String] = [:]
    private var lastObservedGlobalExitIP: String?
    private var pathMonitor: NWPathMonitor?
    private var pathDebounceTask: Task<Void, Never>?
    private var hasHandledInitialPath: Bool = false
    private var pauseCountdownTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var wakeEscortTask: Task<Void, Never>?

    private var fastTask: Task<Void, Never>?
    private var slowTask: Task<Void, Never>?
    private var spinTask: Task<Void, Never>?

    init(startLoops: Bool = true) {
        self.settings = ConfigStore.load()
        self.lastKnownConfigModDate = ConfigStore.configModificationDate()
        MonitorEngine.activeShared = self
        if startLoops {
            requestNotificationPermissionIfNeeded()
            startMonitoring()
            syncGlobeSpinner()
        }
    }

    func requestNotificationPermissionIfNeeded() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func syncGlobeSpinner() {
        spinTask?.cancel()
        spinTask = nil
        guard settings.menuBarDisplayMode.isAnimated else {
            globeFrameIndex = 2
            return
        }
        spinTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 350_000_000)
                if Task.isCancelled { break }
                self.globeFrameIndex = (self.globeFrameIndex + 1) % MenuBarIconRenderer.frameCount
            }
        }
    }

    func startMonitoring() {
        stopMonitoring()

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
        spinTask?.cancel()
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
        spinTask = nil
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
            old.receiveBetaUpdates == newSettings.receiveBetaUpdates &&
            old.monitoredApps == newSettings.monitoredApps

        let intervalChanged = newSettings.refreshIntervalSeconds != old.refreshIntervalSeconds
            || newSettings.exitProbeIntervalSeconds != old.exitProbeIntervalSeconds
        let proxyOrGeoChanged = newSettings.proxyHost != old.proxyHost
            || newSettings.proxyPort != old.proxyPort
            || newSettings.autoDetectProxy != old.autoDetectProxy
            || newSettings.expectedExitIP != old.expectedExitIP
            || newSettings.expectedExitCountry != old.expectedExitCountry
            || newSettings.killSwitchOnExitIPDrift != old.killSwitchOnExitIPDrift
            || newSettings.monitoredApps != old.monitoredApps
        let modeChanged = newSettings.menuBarDisplayMode != old.menuBarDisplayMode

        settings = newSettings
        ConfigStore.save(newSettings)
        lastKnownConfigModDate = ConfigStore.configModificationDate()

        if modeChanged {
            syncGlobeSpinner()
        }

        if newSettings.autoCheckUpdates != old.autoCheckUpdates {
            UpdateManager.shared.rescheduleBackgroundChecks(engine: self)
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
                let modeChanged = reloaded.menuBarDisplayMode != settings.menuBarDisplayMode
                settings = reloaded
                if modeChanged { syncGlobeSpinner() }
                didHotReloadConfig = true
            }
        }

        let currentSettings = settings
        let sampleTime = Date()

        let collected = await Task.detached(priority: .utility) { () -> (
            TunnelHealth,
            [Int32: String],
            [Int32: String],
            [String: [ConnectionRecord]],
            [Int32: (bytesIn: UInt64, bytesOut: UInt64)],
            [String: Bool]
        ) in
            async let healthTask = SystemCollectors.collectTunnelHealth(settings: currentSettings)
            async let procTask = SystemCollectors.collectProcessMap(apps: currentSettings.monitoredApps)
            async let nettopTask = SystemCollectors.collectNettopBytes()

            let health = await healthTask
            let (pidToAppId, pidToName) = await procTask
            let nettop = await nettopTask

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
            return (health, pidToAppId, pidToName, conns, nettop, customPortStatus)
        }.value

        let (health, pidToAppId, _, connectionsByApp, nettopBytes, customPortStatus) = collected

        let proxyTransitionedUp = !wasProxyOpen && health.proxyPortOpen
        if proxyTransitionedUp {
            lastProxyReconnectAt = sampleTime
        }
        wasProxyOpen = health.proxyPortOpen
        tunnelHealth = health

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
            let hasTunnelOnlyWarning = appConfig.requireExplicitProxy
                && !hasDirectLeak
                && nonIPC.contains(where: { $0.routeKind == .shadowrocketTUN })

            let appResolvedProxy = appConfig.resolvedProxy(globalHost: health.detectedProxyHost, globalPort: health.detectedProxyPort)
            let appPortOpen: Bool = appConfig.hasCustomProxy
                ? (customPortStatus["\(appResolvedProxy.host):\(appResolvedProxy.port)"] ?? false)
                : health.proxyPortOpen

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

        globalHistory.append(TrafficPoint(
            timestamp: sampleTime,
            bytesInPerSec: aggSpeedIn,
            bytesOutPerSec: aggSpeedOut,
            safeBytesPerSec: aggSafeSpeed,
            leakBytesPerSec: aggLeakSpeed
        ))
        if globalHistory.count > 60 {
            globalHistory.removeFirst(globalHistory.count - 60)
        }

        if prevSampleTime != nil {
            var updatedStats = dailyStats
            StatsStore.recordSample(
                in: &updatedStats,
                date: sampleTime,
                deltaInByApp: deltaInByApp,
                deltaOutByApp: deltaOutByApp,
                appNames: appNamesMap,
                activeSessionIds: activeSessionIds,
                hasLeak: anyAppHasLeak,
                leakEventsCount: newLeakEvents,
                durationSeconds: dt
            )
            dailyStats = updatedStats
            if sampleTime.timeIntervalSince(lastStatsFlush) >= 30 {
                StatsStore.save(updatedStats)
                lastStatsFlush = sampleTime
            }
        }

        let sortedSessions = sessionMap.values.sorted {
            if $0.isActive != $1.isActive { return $0.isActive }
            return $0.lastSeen > $1.lastSeen
        }
        if sortedSessions.count > 300 {
            let trimmed = Array(sortedSessions.prefix(300))
            sessionMap = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.id, $0) })
            sessions = trimmed
        } else {
            sessions = sortedSessions
        }

        prevPidBytes = nettopBytes
        prevSampleTime = sampleTime
        snapshots = newSnapshots
        lastUpdated = sampleTime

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
    }

    func runSlowDiagnostics() async {
        await runExitProbes()
        let summary = await Task.detached(priority: .utility) {
            AISessionLogScanner.scan()
        }.value
        aiSessionSummary = summary
        await runHealthAudit()
    }

    func runHealthAudit() async {
        let s = settings
        let h = tunnelHealth
        let snaps = snapshots
        let probe = claudeProbe
        let wp = webRTCProbe
        let report = await Task.detached(priority: .utility) {
            HealthAuditEngine.runAudit(
                settings: s,
                tunnelHealth: h,
                snapshots: snaps,
                claudeProbe: probe,
                webRTCProbe: wp
            )
        }.value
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
        case .launchDetectedProxyApp:
            if let app = RuleGenerator.detectedAnyProxyApp() {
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
        case .openProxySettings, .openAppsSettings, .openKillSwitchSettings, .jumpToLeakSessions, .jumpToRules:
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
        let probeData = await Task.detached(priority: .userInitiated) { () -> (ExitProbeResult?, ExitIPQuality?) in
            guard h.proxyPortOpen else { return (nil, nil) }
            let probe = SystemCollectors.probeExitIP(
                targetName: "Claude",
                url: "https://claude.ai/cdn-cgi/trace",
                proxyHost: h.detectedProxyHost,
                proxyPort: h.detectedProxyPort,
                expectedIP: current.expectedExitIP,
                expectedCountry: current.expectedExitCountry
            )
            let quality = SystemCollectors.probeExitIPQuality(
                proxyHost: h.detectedProxyHost,
                proxyPort: h.detectedProxyPort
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

        _ = ConfigStore.toggleClaudeCLIProxyLock(
            enable: true,
            host: h.detectedProxyHost,
            port: h.detectedProxyPort
        )
        updateSettings(updated)
        await refreshSample()
        await runExitProbes()
        await runHealthAudit()

        if let q = quality, q.isHostingDatacenter {
            claudeSetupFeedback = "✓ 已启用 Claude 防封保护（锁IP+断网锁+CLI死绑），但当前出口 \(q.ip) 疑似机房 IP（\(q.isp)），建议切换静态住宅/ISP 节点后点顶部「更新」锁定。"
        } else if !probedIP.isEmpty {
            let ispTag = quality.map { $0.isp.isEmpty ? $0.verdict : "\($0.isp) · \($0.verdict)" } ?? "静态基准"
            claudeSetupFeedback = "✓ 已完成 Claude 防封一键配置：锁定 \(probedIP) (\(probedCountry), \(ispTag)) + 换 IP 自动冻结 + CLI 死绑。"
        } else {
            claudeSetupFeedback = "✓ 已启用断网保护、Claude 换 IP 锁及 CLI 死绑；请开启代理端口后点顶部「锁IP」锁定静态出口。"
        }
    }

    func flushStats() {
        StatsStore.save(dailyStats)
        lastStatsFlush = Date()
    }

    func resetStats() {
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
        guard !isProbing else { return }
        isProbing = true
        defer { isProbing = false }

        let s = settings
        let activeHost = tunnelHealth.detectedProxyHost.isEmpty ? s.proxyHost : tunnelHealth.detectedProxyHost
        let activePort = tunnelHealth.detectedProxyPort > 0 ? tunnelHealth.detectedProxyPort : s.proxyPort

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
        let activeWebRTCLeakApps = snapshots.filter(\.hasWebRTCLeak).map(\.config.name)
        let wpResult = await Task.detached(priority: .utility) {
            SystemCollectors.probeWebRTCLeak(
                knownProxyExitIPs: knownProxyIPs,
                activeWebRTCLeakApps: activeWebRTCLeakApps
            )
        }.value
        webRTCProbe = wpResult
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
            var updatedStats = dailyStats
            StatsStore.recordProbeLatency(in: &updatedStats, latencyMs: ms)
            dailyStats = updatedStats
        }

        if tunnelHealth.proxyPortOpen, let actualIP = cProbe?.ip, !actualIP.isEmpty {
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
                case "leak": content.title = "🚨 AI 直连泄漏告警"
                case "webrtc_leak": content.title = "📡 WebRTC / UDP 泄漏告警"
                case "killswitch": content.title = "🛡️ 断网保护已触发"
                default: content.title = "⚠️ AI 出口异常"
                }
                content.body = alert.message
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
        if snapshots.contains(where: { $0.hasDirectLeak || $0.hasWebRTCLeak || $0.geoViolationMessage != nil || $0.exitIPDriftMessage != nil }) {
            return .leak
        }
        if tunnelHealth.proxyPortOpen, claudeProbe?.matchesExpected == false {
            return .leak
        }
        if !frozenApps.isEmpty || !tunnelHealth.proxyPortOpen || webRTCProbe?.status == .leaked || snapshots.contains(where: { $0.hasTunnelOnlyWarning }) {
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
        Task {
            await self.refreshSample()
            await self.runExitProbes()
        }
    }

    func triggerWakeOrNetworkGuard(reason: String) {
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

        let country: String = {
            if !tunnelHealth.proxyPortOpen { return "OFF" }
            return claudeProbe?.country ?? generalProbe?.country ?? (settings.expectedExitCountry.isEmpty ? "OK" : settings.expectedExitCountry)
        }()

        switch settings.menuBarDisplayMode {
        case .protectedGlobe, .spinningGlobe:
            return !tunnelHealth.proxyPortOpen ? "OFF" : ""
        case .globeWithUpDown:
            if !tunnelHealth.proxyPortOpen { return "OFF" }
            return "↑\(ByteFormatter.compactSpeed(totalSpeedOutBps)) ↓\(ByteFormatter.compactSpeed(totalSpeedInBps))"
        case .globeWithCountry:
            return country
        case .spinningGlobeWithSpeed:
            if !tunnelHealth.proxyPortOpen { return "OFF" }
            return "\(country) · ↓\(ByteFormatter.compactSpeed(totalSpeedInBps))"
        }
    }
}
