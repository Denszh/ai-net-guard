import AppKit
import SwiftUI

enum DashboardNavTab: String, CaseIterable, Identifiable {
    case overview = "总览看板"
    case tools = "体检工具"
    case connections = "实时会话"
    case stats = "流量统计"
    case alerts = "告警日志"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .overview: return "shield.lefthalf.filled"
        case .connections: return "point.3.connected.trianglepath.dotted"
        case .stats: return "chart.bar.xaxis"
        case .tools: return "wrench.and.screwdriver"
        case .alerts: return "bell.badge"
        }
    }
}

struct DashboardWindowView: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.colorScheme) private var systemColorScheme
    @ObservedObject private var updater = UpdateManager.shared
    @ObservedObject private var starStore = StarPromptStore.shared

    @State private var selectedTab: DashboardNavTab = .overview
    @State private var selectedRouteAppId: String? = nil
    @State private var highlightedRouteAppId: String? = nil
    @State private var expandedAppId: String? = nil
    @State private var trafficChartMode: TrafficChartMode = .upDown
    @State private var filterAppId: String? = nil
    @State private var filterOnlyAnomalies: Bool = false
    @State private var showHelpGlossary: Bool = false
    @State private var quickRouteTarget: QuickRouteTarget? = nil
    @State private var showUpdateSheet: Bool = false
    @State private var showFeedbackSheet: Bool = false
    @State private var showGlassControls: Bool = false

    private var palette: AppPalette {
        AppPalette.resolve(mode: engine.settings.themeMode, systemScheme: systemColorScheme)
    }

    private var displayedRouteSnapshots: [AppNetworkSnapshot] {
        var list = engine.snapshots.filter { $0.config.isPriority }
        if list.isEmpty,
           let fallback = engine.snapshots.first(where: \.isRunning) ?? engine.snapshots.first {
            list.append(fallback)
        }
        if let selectedRouteAppId,
           !list.contains(where: { $0.id == selectedRouteAppId }),
           let chosen = engine.snapshots.first(where: { $0.id == selectedRouteAppId }),
           list.count < 4 {
            list.append(chosen)
        }
        return Array(list.prefix(4))
    }

    private var focusedSnapshot: AppNetworkSnapshot? {
        if let selectedRouteAppId,
           let match = engine.snapshots.first(where: { $0.id == selectedRouteAppId }) {
            return match
        }
        return displayedRouteSnapshots.first
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 192)

            Divider().ignoresSafeArea(edges: .top)

            mainContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PopoverBackdrop().ignoresSafeArea())
        .environment(\.appPalette, palette)
        .environment(\.glassTint, engine.settings.glassTint)
        .preferredColorScheme(engine.settings.themeMode.preferredScheme)
        .sheet(item: $quickRouteTarget) { target in
            AppRouteQuickSheet(appId: target.id)
                .environmentObject(engine)
        }
        .sheet(isPresented: $showUpdateSheet) {
            UpdateChangelogSheet(
                activeProxyHost: engine.tunnelHealth.proxyPortOpen ? engine.tunnelHealth.detectedProxyHost : nil,
                activeProxyPort: engine.tunnelHealth.proxyPortOpen ? engine.tunnelHealth.detectedProxyPort : nil,
                compact: false,
                onDismiss: { showUpdateSheet = false }
            )
            .environmentObject(engine)
            .environment(\.appPalette, palette)
            .environment(\.glassTint, engine.settings.glassTint)
        }
        .sheet(isPresented: $showFeedbackSheet) {
            IssueFeedbackSheet(onDismiss: { showFeedbackSheet = false })
                .environmentObject(engine)
                .environment(\.appPalette, palette)
                .environment(\.glassTint, engine.settings.glassTint)
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                SelfAppIconView(
                    size: 28,
                    isAlert: engine.overallStatus == .leak || !engine.frozenApps.isEmpty
                )
                VStack(alignment: .leading, spacing: 1) {
                    Text("AI NetGuard")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("v\(UpdateManager.currentVersion)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.textMuted)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 34)
            .padding(.bottom, 12)

            ScrollView {
                VStack(spacing: 4) {
                    ForEach(DashboardNavTab.allCases) { tab in
                        let isSelected = selectedTab == tab
                        Button {
                            selectedTab = tab
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: tab.icon)
                                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                                    .frame(width: 16)
                                    .foregroundStyle(isSelected ? palette.tunnel : palette.textSecondary)
                                Text(tab.rawValue)
                                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)
                                Spacer()
                                if tab == .alerts && !engine.alerts.isEmpty {
                                    Text("\(engine.alerts.count)")
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1)
                                        .background(palette.danger)
                                        .foregroundStyle(Color.white)
                                        .clipShape(Capsule())
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(palette.isDark ? Color.white.opacity(0.14) : Color.white.opacity(0.72))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(palette.isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.08), lineWidth: 0.5)
                                        )
                                }
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)

            VStack(alignment: .leading, spacing: 8) {
                Button {
                    showHelpGlossary.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "questionmark.circle")
                            .font(.system(size: 11.5))
                        Text("新手引导 & 名词")
                            .font(.system(size: 11.5, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(palette.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .liquidGlassPill()
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showHelpGlossary, arrowEdge: .trailing) {
                    HelpGlossaryPopoverView(
                        onReopenOnboarding: {
                            showHelpGlossary = false
                            OnboardingWindowController.shared.show(engine: engine, initialStep: .scan)
                        },
                        onOpenAbout: {
                            showHelpGlossary = false
                            SettingsWindowController.shared.show(engine: engine, section: .about)
                        },
                        onOpenFeedback: {
                            showHelpGlossary = false
                            showFeedbackSheet = true
                        }
                    )
                    .environment(\.appPalette, palette)
                }

                Button {
                    showUpdateSheet = true
                    if updater.availableUpdate == nil {
                        let proxyHost = engine.tunnelHealth.proxyPortOpen ? engine.tunnelHealth.detectedProxyHost : nil
                        let proxyPort = engine.tunnelHealth.proxyPortOpen ? engine.tunnelHealth.detectedProxyPort : nil
                        Task {
                            await updater.checkForUpdates(
                                manual: true,
                                includePrerelease: engine.settings.receiveBetaUpdates,
                                proxyHost: proxyHost,
                                proxyPort: proxyPort
                            )
                        }
                    }
                } label: {
                    let isReady: Bool = {
                        if case .readyToInstall = updater.state { return true }
                        return false
                    }()
                    HStack(spacing: 6) {
                        Image(systemName: isReady ? "arrow.triangle.2.circlepath.circle.fill" : (updater.availableUpdate != nil ? "arrow.down.circle.fill" : "arrow.down.circle"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(isReady ? palette.safe : (updater.availableUpdate != nil ? palette.tunnel : palette.textSecondary))
                        Text(isReady ? "重启更新 \(updater.availableUpdate?.version ?? "")" : (updater.availableUpdate.map { "更新 \($0.version)" } ?? "更新日志"))
                            .font(.system(size: 11.5, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(isReady ? palette.safe : (updater.availableUpdate != nil ? palette.tunnel : palette.textSecondary))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .liquidGlassPill()
                }
                .buttonStyle(.plain)

                Button {
                    showFeedbackSheet = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "envelope")
                            .font(.system(size: 11.5))
                        Text("反馈问题")
                            .font(.system(size: 11.5, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(palette.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .liquidGlassPill()
                }
                .buttonStyle(.plain)

                Button {
                    NSWorkspace.shared.open(UpdateManager.repoURL)
                } label: {
                    HStack(spacing: 6) {
                        GitHubIconView(size: 11.5)
                        Text("GitHub 仓库")
                            .font(.system(size: 11.5, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(palette.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .liquidGlassPill()
                }
                .buttonStyle(.plain)

                Button {
                    showGlassControls.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11.5))
                        Text("玻璃质感")
                            .font(.system(size: 11.5, weight: .medium))
                        Spacer()
                        Text("\(Int((engine.settings.glassTint * 100).rounded()))%")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(palette.textMuted)
                    }
                    .foregroundStyle(palette.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .liquidGlassPill()
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showGlassControls, arrowEdge: .trailing) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("外观与玻璃质感")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)

                        Picker("", selection: Binding(
                            get: { engine.settings.themeMode },
                            set: { var s = engine.settings; s.themeMode = $0; engine.updateSettings(s) }
                        )) {
                            ForEach(AppThemeMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("玻璃着色深度")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(palette.textSecondary)
                                Spacer()
                                Text("\(Int((engine.settings.glassTint * 100).rounded()))%")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(palette.textSecondary)
                                if abs(engine.settings.glassTint - 0.45) > 0.02 {
                                    Button("默认") {
                                        var s = engine.settings
                                        s.glassTint = 0.45
                                        engine.updateSettings(s)
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(palette.tunnel)
                                }
                            }

                            Slider(
                                value: Binding(
                                    get: { engine.settings.glassTint },
                                    set: { val in
                                        var s = engine.settings
                                        s.glassTint = val
                                        engine.updateSettings(s)
                                    }
                                ),
                                in: 0.0...1.0
                            )
                            .controlSize(.small)

                            HStack {
                                Text("极透玻璃")
                                Spacer()
                                Text("高对比磨砂")
                            }
                            .font(.system(size: 9.5))
                            .foregroundStyle(palette.textMuted)
                        }
                    }
                    .padding(12)
                    .frame(width: 248)
                    .environment(\.appPalette, palette)
                }

                Button {
                    SettingsWindowController.shared.show(engine: engine)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 11.5))
                        Text("偏好设置")
                            .font(.system(size: 11.5, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(palette.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .liquidGlassPill()
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(palette.color(for: engine.overallStatus))
                            .frame(width: 6, height: 6)
                        Text(engine.isKillSwitchPaused ? "保护已暂停" : engine.overallStatus.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                    }

                    HStack(spacing: 4) {
                        if let proxyPath = engine.tunnelHealth.detectedProxyAppPath {
                            AppIconView(
                                bundlePath: proxyPath,
                                fallbackSymbol: "network",
                                size: 12,
                                appNameHint: engine.tunnelHealth.detectedProxyAppName
                            )
                        }
                        Text("\(engine.tunnelHealth.detectedProxyAppName ?? "代理") :\(String(engine.tunnelHealth.detectedProxyPort))")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                    }

                    Text("↓\(ByteFormatter.compactSpeed(engine.totalSpeedInBps)) · 直连 \(ByteFormatter.compactSpeed(engine.latestLeakSpeedBps))")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(engine.latestLeakSpeedBps > 0 ? palette.danger : palette.textMuted)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .liquidGlassCard(cornerRadius: 10)
            }
            .padding(10)
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        switch selectedTab {
        case .overview:
            overviewDashboardScroll
        case .connections:
            ConnectionsTabView(selectedAppId: $filterAppId, onlyAnomalies: $filterOnlyAnomalies)
                .padding(8)
        case .stats:
            StatsTabView()
                .padding(8)
        case .tools:
            ToolsTabView(
                onOpenSettings: { section in
                    SettingsWindowController.shared.show(engine: engine, section: section)
                },
                onJumpToLeakSessions: {
                    filterAppId = nil
                    filterOnlyAnomalies = true
                    selectedTab = .connections
                }
            )
            .padding(8)
        case .alerts:
            AlertsTabView()
                .padding(8)
        }
    }

    private var overviewDashboardScroll: some View {
        ScrollView {
            VStack(spacing: 12) {
                heroProtectionBanner

                OnboardingStatusStrip(engine: engine, fromPopover: false)

                if let notice = engine.networkGuardNotice {
                    HStack(spacing: 8) {
                        if engine.isGuardEscorting {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "checkmark.shield.fill")
                                .foregroundStyle(palette.tunnel)
                        }
                        Text(notice)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .liquidGlassCard(accent: palette.tunnel, tint: palette.tunnel.opacity(0.10), cornerRadius: 10)
                }

                if engine.webRTCProbe?.status == .leaked || engine.snapshots.contains(where: \.hasWebRTCLeak) {
                    HStack(spacing: 8) {
                        Image(systemName: "antenna.radiowaves.left.and.right.slash")
                            .foregroundStyle(palette.danger)
                        Text("WebRTC / UDP 防泄漏告警：\(engine.webRTCProbe?.detail ?? "检测到直连 UDP/STUN 套接字")")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        Button("重新测速") {
                            Task { await engine.runExitProbes() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.danger)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .liquidGlassCard(accent: palette.danger, tint: palette.danger.opacity(0.10), cornerRadius: 10)
                }

                // Wide Converging Multi-Lane Network Route Map Card
                let routeSnaps = displayedRouteSnapshots
                let anyRouteLeak = routeSnaps.contains(where: { $0.hasDirectLeak || $0.hasWebRTCLeak }) || engine.webRTCProbe?.status == .leaked
                NetworkRouteMapView(
                    snapshots: routeSnaps,
                    allSnapshots: engine.snapshots,
                    tunnelHealth: engine.tunnelHealth,
                    fallbackProbe: engine.claudeProbe ?? engine.generalProbe,
                    hasBaseline: !engine.settings.expectedExitIP.isEmpty || !engine.settings.expectedExitCountry.isEmpty,
                    isProbing: engine.isProbing,
                    webRTCProbe: engine.webRTCProbe,
                    highlightedAppId: $highlightedRouteAppId,
                    compact: false,
                    onSelectApp: { appId in
                        withAnimation(.easeInOut(duration: 0.16)) {
                            selectedRouteAppId = appId
                        }
                    },
                    onProbeNow: {
                        Task { await engine.runExitProbes() }
                    }
                )
                .padding(14)
                .liquidGlassCard(
                    accent: anyRouteLeak ? palette.danger : nil,
                    tint: anyRouteLeak ? palette.danger.opacity(0.06) : nil,
                    cornerRadius: 12
                )

                // 3-Column KPI Grid
                kpiGrid

                // Spacious Traffic Chart Card
                GlobalTrafficChartView(
                    history: engine.globalHistory,
                    mode: $trafficChartMode,
                    peakBps: engine.peakTotalSpeedBps,
                    speedInBps: engine.totalSpeedInBps,
                    speedOutBps: engine.totalSpeedOutBps,
                    safeBps: engine.latestSafeSpeedBps,
                    leakBps: engine.latestLeakSpeedBps,
                    height: 110,
                    compact: false
                )
                .padding(14)
                .liquidGlassCard(cornerRadius: 12)

                // Monitored Apps Grouped List
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("应用监控 (\(engine.snapshots.count))")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                        Spacer()
                        Text("点击应用可高亮对应出口线路")
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.textMuted)
                    }
                    .padding(.horizontal, 2)

                    if engine.snapshots.isEmpty {
                        Text("暂无监控应用，请在设置中添加")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textMuted)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                            .liquidGlassCard(cornerRadius: 12)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(engine.snapshots.enumerated()), id: \.element.id) { index, snapshot in
                                if index > 0 {
                                    Divider()
                                        .opacity(0.16)
                                        .padding(.leading, 46)
                                        .padding(.trailing, 10)
                                }
                                AppMonitorRow(
                                    snapshot: snapshot,
                                    proxyHost: engine.tunnelHealth.detectedProxyHost,
                                    proxyPort: engine.tunnelHealth.detectedProxyPort,
                                    isExpanded: expandedAppId == snapshot.id,
                                    isRouteFocused: displayedRouteSnapshots.contains(where: { $0.id == snapshot.id }),
                                    onToggleExpand: {
                                        withAnimation(.easeInOut(duration: 0.16)) {
                                            let willExpand = (expandedAppId != snapshot.id)
                                            selectedRouteAppId = snapshot.id
                                            expandedAppId = willExpand ? snapshot.id : nil
                                            highlightedRouteAppId = willExpand ? snapshot.id : nil
                                        }
                                    },
                                    onInspectConnections: {
                                        filterAppId = snapshot.id
                                        filterOnlyAnomalies = false
                                        selectedTab = .connections
                                    },
                                    onResumeFrozen: {
                                        engine.resumeFrozenApp(appId: snapshot.id)
                                    },
                                    onQuickRoute: {
                                        quickRouteTarget = QuickRouteTarget(id: snapshot.id)
                                    },
                                    onDisableStrictProxy: {
                                        engine.setAppRequireExplicitProxy(appId: snapshot.id, enabled: false)
                                    }
                                )
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .liquidGlassCard(cornerRadius: 12)
                    }
                }

                if starStore.shouldShow(
                    healthScore: engine.healthReport?.score ?? 0,
                    hasLeak: engine.overallStatus == .leak
                ) {
                    StarPromptBannerCard(compact: false)
                }
            }
            .padding(16)
            .animation(.easeOut(duration: 0.2), value: starStore.justStarred)
            .animation(.easeOut(duration: 0.2), value: starStore.isStarred)
        }
    }

    private var heroProtectionBanner: some View {
        let isLeak = engine.overallStatus == .leak
        let isPaused = engine.isKillSwitchPaused
        let ksEnabled = engine.settings.killSwitchEnabled

        let bannerColor: Color = {
            if isLeak { return palette.danger }
            if isPaused || !engine.tunnelHealth.proxyPortOpen { return palette.warning }
            if ksEnabled { return palette.safe }
            return palette.tunnel
        }()

        let title: String = {
            if isLeak { return "检测到直连或出口异常!" }
            if isPaused { return "断网保护已临时暂停（剩余 \(engine.killSwitchPauseRemainingText ?? "00:00")）" }
            if ksEnabled { return "安全保护已开启" }
            return "当前为仅监控模式"
        }()

        let detail: String = {
            if isLeak {
                return "存在直连或出口漂移风险，请立即核查下方告警。"
            }
            if isPaused {
                return "暂停期间不自动冻结应用，倒计时结束后恢复保护。"
            }
            if ksEnabled {
                return "代理断开或出口变动时自动「\(engine.settings.killSwitchAction.shortLabel)」防护。"
            }
            return "当前仅记录流量与出口，建议开启右侧「断网保护」。"
        }()

        return HStack(spacing: 12) {
            Image(systemName: isLeak ? "exclamationmark.shield.fill" : (ksEnabled && !isPaused ? "lock.shield.fill" : "shield.lefthalf.filled"))
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(bannerColor)
                .frame(width: 40, height: 40)
                .background(bannerColor.opacity(0.16))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(palette.textPrimary)
                    Text(ksEnabled ? engine.settings.killSwitchAction.shortLabel : "仅监控")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(bannerColor.opacity(0.18))
                        .foregroundStyle(bannerColor)
                        .clipShape(Capsule())
                }
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            HStack(spacing: 7) {
                Button {
                    Task { await engine.runExitProbes() }
                } label: {
                    Label(engine.isProbing ? "测速中..." : "测一下网速", systemImage: "speedometer")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5.5)
                        .liquidGlassPill()
                        .foregroundStyle(palette.textPrimary)
                }
                .buttonStyle(.plain)
                .disabled(engine.isProbing)

                KillSwitchPauseControl(engine: engine)

                Toggle("", isOn: Binding(
                    get: { engine.settings.killSwitchEnabled },
                    set: { val in
                        var s = engine.settings
                        s.killSwitchEnabled = val
                        engine.updateSettings(s)
                        if !val {
                            engine.resumeKillSwitchImmediately()
                            engine.resumeAllFrozenApps()
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
        }
        .padding(14)
        .liquidGlassCard(accent: isLeak || isPaused ? bannerColor : nil, tint: (isLeak || isPaused) ? bannerColor.opacity(0.08) : nil, cornerRadius: 12)
    }

    private var kpiGrid: some View {
        let probe = focusedSnapshot?.appExitProbe ?? engine.claudeProbe ?? engine.generalProbe
        let runningCount = engine.snapshots.filter(\.isRunning).count
        let totalConns = engine.snapshots.reduce(0) { $0 + $1.connections.count }
        let latencyText: (text: String, color: Color) = {
            guard let ms = probe?.latencyMs, probe?.ip != nil else {
                return (engine.tunnelHealth.proxyPortOpen ? "等待探测" : "代理离线", palette.textMuted)
            }
            let q = LatencyQuality.classify(ms: ms)
            let c: Color = q == .fast ? palette.safe : (q == .moderate ? palette.warning : palette.danger)
            return ("延迟 \(ms)ms · \(q.label)", c)
        }()

        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            // Card 1: 当前实时网速
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("当前实时网速", systemImage: "arrow.down.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.tunnel)
                    Spacer()
                    Text("累计 \(ByteFormatter.total(engine.totalSessionBytes))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.textMuted)
                }

                Text(ByteFormatter.speed(engine.totalSpeedInBps))
                    .font(.system(size: 20, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.tunnel)
                    .lineLimit(1)

                Text("上传 \(ByteFormatter.compactSpeed(engine.totalSpeedOutBps)) · 直连 \(ByteFormatter.compactSpeed(engine.latestLeakSpeedBps))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(engine.latestLeakSpeedBps > 0 ? palette.danger : palette.textSecondary)
                    .lineLimit(1)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlassCard(cornerRadius: 12)

            // Card 2: 当前安全出口
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    HStack(spacing: 5) {
                        if let proxyPath = engine.tunnelHealth.detectedProxyAppPath {
                            AppIconView(
                                bundlePath: proxyPath,
                                fallbackSymbol: "network",
                                size: 14,
                                appNameHint: engine.tunnelHealth.detectedProxyAppName
                            )
                        }
                        Text("当前安全出口")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                }

                Text(probe?.ip ?? (probe?.country.map { "\($0) · \(probe?.colo ?? "域名分流")" } ?? (engine.tunnelHealth.proxyPortOpen ? "探测中..." : "代理离线")))
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    Circle()
                        .fill(latencyText.color)
                        .frame(width: 5.5, height: 5.5)
                    Text("\(CountryFlag.emoji(for: probe?.country)) \(probe?.country ?? "-")/\(probe?.colo ?? "-") · \(latencyText.text)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlassCard(cornerRadius: 12)

            // Card 3: 监控中的应用
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("监控中的应用", systemImage: "square.grid.2x2")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.safe)
                    Spacer()
                    Text("\(totalConns) 活跃连接")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.textMuted)
                }

                Text("运行中 \(runningCount) / \(engine.snapshots.count)")
                    .font(.system(size: 18, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)

                let auditScore = engine.healthReport?.score ?? 0
                if engine.settings.hasClaudeEnabled && !engine.tunnelHealth.claudeSettingsBound && engine.tunnelHealth.proxyPortOpen {
                    Button {
                        OnboardingWindowController.shared.show(engine: engine, initialStep: .checklist)
                    } label: {
                        Text("⚠️ Claude 终端未绑定代理 · 去处理 →")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(palette.warning)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("安全体检评分 \(auditScore)/100")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(auditScore >= 85 ? palette.safe : palette.warning)
                        .lineLimit(1)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlassCard(cornerRadius: 12)
        }
    }
}
