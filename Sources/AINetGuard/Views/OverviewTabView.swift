import AppKit
import Charts
import SwiftUI

enum TrafficChartMode: String, CaseIterable, Identifiable {
    case upDown = "上下行"
    case safeVsLeak = "代理/直连"

    var id: String { rawValue }
}

struct OverviewTabView: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.appPalette) private var palette
    @ObservedObject private var starStore = StarPromptStore.shared
    let onJumpToConnections: (String) -> Void
    var onJumpToTools: () -> Void = {}
    @AppStorage("guardProxyCardCollapsePref") private var guardProxyCollapsePref: String = "auto"
    @State private var expandedAppId: String? = nil
    @State private var selectedRouteAppId: String? = nil
    @State private var highlightedRouteAppId: String? = nil
    @State private var trafficChartMode: TrafficChartMode = .upDown
    @State private var quickRouteTarget: QuickRouteTarget? = nil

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

    private var focusedRouteSnapshot: AppNetworkSnapshot? {
        if let selectedRouteAppId,
           let match = engine.snapshots.first(where: { $0.id == selectedRouteAppId }) {
            return match
        }
        return displayedRouteSnapshots.first
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 9) {
                if let notice = engine.networkGuardNotice {
                    wakeGuardBanner(notice: notice)
                }

                if engine.webRTCProbe?.status == .leaked || engine.snapshots.contains(where: \.hasWebRTCLeak) {
                    webRTCLeakBanner
                }

                unifiedOverviewCard

                OnboardingStatusStrip(engine: engine, fromPopover: true)

                guardProxyCard

                if !engine.frozenApps.isEmpty {
                    frozenBanner
                }

                HStack {
                    Text("应用监控 (\(engine.snapshots.count))")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                    Spacer()
                    Text("累计 \(ByteFormatter.total(engine.totalSessionBytes))")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.textSecondary)
                }
                .padding(.horizontal, 2)
                .padding(.top, 2)

                if engine.snapshots.isEmpty {
                    Text("暂无监控应用，请在设置中添加")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textMuted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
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
                            let useClaudeGate = snapshot.id == "claude" && engine.guardProxyStatus.running && engine.guardProxyStatus.listenPort > 0
                            AppMonitorRow(
                                snapshot: snapshot,
                                proxyHost: useClaudeGate ? "127.0.0.1" : engine.tunnelHealth.detectedProxyHost,
                                proxyPort: useClaudeGate ? engine.guardProxyStatus.listenPort : engine.tunnelHealth.detectedProxyPort,
                                proxyScheme: useClaudeGate ? "http" : "socks5",
                                isExpanded: expandedAppId == snapshot.id,
                                isRouteFocused: displayedRouteSnapshots.contains(where: { $0.id == snapshot.id }),
                                onToggleExpand: {
                                    withAnimation(AppMotion.snappy) {
                                        let willExpand = (expandedAppId != snapshot.id)
                                        selectedRouteAppId = snapshot.id
                                        expandedAppId = willExpand ? snapshot.id : nil
                                        highlightedRouteAppId = willExpand ? snapshot.id : nil
                                    }
                                },
                                onInspectConnections: {
                                    onJumpToConnections(snapshot.id)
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

                if starStore.shouldShow(
                    healthScore: engine.healthReport?.score ?? 0,
                    hasLeak: engine.overallStatus == .leak
                ) {
                    StarPromptBannerCard(compact: true)
                }
            }
            .padding(11)
            .animation(.easeOut(duration: 0.2), value: starStore.justStarred)
            .animation(.easeOut(duration: 0.2), value: starStore.isStarred)
        }
        .sheet(item: $quickRouteTarget) { target in
            AppRouteQuickSheet(appId: target.id)
                .environmentObject(engine)
        }
    }

    private func wakeGuardBanner(notice: String) -> some View {
        HStack(spacing: 7) {
            if engine.isGuardEscorting {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.tunnel)
            }
            Text(L10n.t(notice))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .liquidGlassCard(accent: palette.tunnel, tint: palette.tunnel.opacity(0.10), cornerRadius: 10)
    }

    private var webRTCLeakBanner: some View {
        let msg = engine.webRTCProbe?.detail ?? "检测到应用直连 WebRTC / UDP 套接字"
        return HStack(spacing: 7) {
            Image(systemName: "antenna.radiowaves.left.and.right.slash")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.danger)
            Text("WebRTC 告警：\(msg)")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("重测") {
                Task { await engine.runExitProbes() }
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.danger)
            .controlSize(.mini)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6.5)
        .liquidGlassCard(accent: palette.danger, tint: palette.danger.opacity(0.12), cornerRadius: 10)
    }

    private var frozenBanner: some View {
        let names = engine.frozenApps.values.map { $0.appName }.sorted().joined(separator: "、")
        let hasIPDrift = engine.snapshots.contains(where: { $0.exitIPDriftMessage != nil })
        return HStack(spacing: 6) {
            Image(systemName: "pause.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(palette.warning)
            Text("已冻结: \(names)")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
            Spacer()
            if hasIPDrift, engine.claudeProbe?.ip != nil {
                Button("接受新IP并恢复") {
                    engine.acceptCurrentExitIPAndResume()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.tunnel)
                .controlSize(.mini)
            }
            Button("恢复") {
                engine.resumeAllFrozenApps()
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.warning)
            .controlSize(.mini)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .liquidGlassCard(accent: palette.warning, tint: palette.warning.opacity(0.12))
    }

    private var unifiedOverviewCard: some View {
        let focusSnap = focusedRouteSnapshot
        let probe = focusSnap?.appExitProbe ?? engine.claudeProbe
        let hasBaseline = !engine.settings.expectedExitIP.isEmpty || !engine.settings.expectedExitCountry.isEmpty
        let isMatch: Bool? = {
            if let geoErr = focusSnap?.geoViolationMessage, !geoErr.isEmpty { return false }
            if let driftErr = focusSnap?.exitIPDriftMessage, !driftErr.isEmpty { return false }
            if focusSnap?.config.id == "claude" { return probe?.matchesExpected }
            return nil
        }()

        let routeSnaps = displayedRouteSnapshots
        let overviewAlertColor: Color? = {
            if routeSnaps.contains(where: { $0.hasDirectLeak || $0.hasWebRTCLeak || $0.geoViolationMessage != nil || $0.exitIPDriftMessage != nil })
                || engine.webRTCProbe?.status == .leaked
                || isMatch == false {
                return palette.danger
            }
            if engine.isKillSwitchPaused || (!engine.tunnelHealth.proxyPortOpen && !engine.tunnelHealth.shadowrocketTunnelUp) {
                return palette.warning
            }
            return nil
        }()

        let effectivelyActive = engine.isKillSwitchEffectivelyActive

        return VStack(alignment: .leading, spacing: 8) {
            // 1. 断网保护 + 临时暂停 5/15/30m 控制行
            HStack(spacing: 7) {
                Image(systemName: effectivelyActive ? "lock.shield.fill" : (engine.isKillSwitchPaused ? "pause.circle.fill" : "shield.slash"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(effectivelyActive ? palette.safe : (engine.isKillSwitchPaused ? palette.warning : palette.textSecondary))

                Text("断网保护")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)

                Text(L10n.t(effectivelyActive ? engine.settings.killSwitchAction.shortLabel : (engine.isKillSwitchPaused ? "已暂停" : "仅监控")))
                    .font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        (effectivelyActive ? palette.safe : (engine.isKillSwitchPaused ? palette.warning : palette.textMuted)).opacity(0.16)
                    )
                    .foregroundStyle(effectivelyActive ? palette.safe : (engine.isKillSwitchPaused ? palette.warning : palette.textSecondary))
                    .clipShape(Capsule())

                Spacer(minLength: 4)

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

            Divider().opacity(0.18)

            // 2. 动态多路星标网络连接路线图
            NetworkRouteMapView(
                snapshots: routeSnaps,
                allSnapshots: engine.snapshots,
                tunnelHealth: engine.tunnelHealth,
                fallbackProbe: engine.claudeProbe ?? engine.generalProbe,
                hasBaseline: hasBaseline,
                isProbing: engine.isProbing,
                webRTCProbe: engine.webRTCProbe,
                highlightedAppId: $highlightedRouteAppId,
                compact: true,
                isVisible: engine.isPanelVisible,
                onSelectApp: { appId in
                    withAnimation(.easeInOut(duration: 0.16)) {
                        selectedRouteAppId = appId
                    }
                },
                onProbeNow: {
                    Task { await engine.runExitProbes() }
                }
            )

            Divider().opacity(0.18)

            // 3. 平滑总流量曲线（支持上下行 vs 通道/泄漏切换 + 峰值显示）
            GlobalTrafficChartView(
                history: engine.globalHistory,
                mode: $trafficChartMode,
                peakBps: engine.peakTotalSpeedBps,
                speedInBps: engine.totalSpeedInBps,
                speedOutBps: engine.totalSpeedOutBps,
                safeBps: engine.latestSafeSpeedBps,
                leakBps: engine.latestLeakSpeedBps,
                height: 42,
                compact: true
            )
        }
        .padding(10)
        .liquidGlassCard(
            accent: overviewAlertColor,
            tint: overviewAlertColor.map { $0.opacity(0.08) },
            cornerRadius: 12
        )
    }

    private var guardProxyCard: some View {
        let gp = engine.guardProxyStatus
        let s = engine.settings
        let h = engine.tunnelHealth
        let port = gp.listenPort > 0 ? gp.listenPort : s.guardProxyPort
        let up = gp.upstreamAddr.isEmpty ? "\(h.detectedProxyHost):\(h.detectedProxyPort)" : gp.upstreamAddr
        let isPureTun = !h.proxyPortOpen && h.shadowrocketTunnelUp
        let hasError = !gp.lastError.isEmpty || gp.proxyLoopDetected
        let isCollapsed: Bool = {
            switch guardProxyCollapsePref {
            case "collapsed": return !hasError
            case "expanded": return false
            default: return !hasError
            }
        }()
        let compactBadgeText: String = {
            if !gp.lastError.isEmpty { return "启动失败" }
            if gp.running { return "守护中 :\(port)" }
            return isPureTun ? "纯 TUN 无需" : "未开启"
        }()

        return VStack(alignment: .leading, spacing: 6.5) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        guardProxyCollapsePref = isCollapsed ? "expanded" : "collapsed"
                    }
                } label: {
                    HStack(spacing: 5.5) {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(palette.textMuted)
                            .frame(width: 9)

                        Image(systemName: gp.running ? "checkmark.shield.fill" : "shield")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(gp.running ? palette.safe : palette.textSecondary)

                        Text("安全闸门")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

                        StatusBadge(
                            text: compactBadgeText,
                            color: gp.running ? palette.safe : (gp.lastError.isEmpty ? palette.textMuted : palette.danger)
                        )
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .help(L10n.t(gp.running ? "本地安全闸门 127.0.0.1:\(port) → \(up)" : gp.lastError))

                        if s.hasClaudeEnabled && h.claudeBoundToGuardProxy {
                            StatusBadge(text: "Claude 已接入", color: palette.safe)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }

                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.t(isCollapsed ? "展开详情" : "收起详情"))

                Toggle("", isOn: Binding(
                    get: { engine.settings.guardProxyEnabled },
                    set: { val in
                        if val && s.hasClaudeEnabled && !h.claudeBoundToGuardProxy {
                            guardProxyCollapsePref = "expanded"
                        }
                        engine.setGuardProxyEnabled(val)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            if !isCollapsed {
                let claudeSnap = engine.snapshots.first(where: { $0.id == "claude" })
                let claudeBundle = claudeSnap?.config.bundlePath ?? "/Applications/Claude.app"
                let hasClaudeDesktop = FileManager.default.fileExists(atPath: claudeBundle)
                let desktopViaGate = gp.running && (claudeSnap?.connections.contains(where: {
                    $0.remotePort == port && ($0.remoteIP == "127.0.0.1" || $0.remoteIP == "::1")
                }) ?? false)

                HStack(spacing: 6) {
                    if s.hasClaudeEnabled {
                        Button(L10n.t(h.claudeBoundToGuardProxy ? "取消接入" : "接入 Claude")) {
                            _ = engine.bindClaudeToGuardProxy(!h.claudeBoundToGuardProxy)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(h.claudeBoundToGuardProxy ? palette.tunnel : palette.safe)
                        .controlSize(.mini)
                    }

                    Button("测试拦截") {
                        Task { _ = await engine.runGuardProxyDrill() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    if s.hasClaudeEnabled && gp.running && hasClaudeDesktop {
                        if desktopViaGate {
                            StatusBadge(text: "桌面版已走闸门", color: palette.safe)
                        } else {
                            Button("经闸门重启桌面版") {
                                _ = engine.launchClaudeDesktopViaGuardProxy()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }

                    Spacer(minLength: 2)
                }

                HStack(spacing: 10) {
                    Toggle("每次建连实时核验 (0缓存)", isOn: Binding(
                        get: { engine.settings.guardProxyStrictNoCache },
                        set: { val in
                            engine.setGuardProxyStrictNoCache(val)
                        }
                    ))
                    .font(.system(size: 10))
                    .foregroundStyle(palette.textSecondary)
                    .toggleStyle(.checkbox)
                    .controlSize(.mini)

                    Toggle("退出保持拦截", isOn: Binding(
                        get: { engine.settings.guardProxyFailClosedOnQuit },
                        set: { val in
                            engine.setGuardProxyFailClosedOnQuit(val)
                        }
                    ))
                    .font(.system(size: 10))
                    .foregroundStyle(palette.textSecondary)
                    .toggleStyle(.checkbox)
                    .controlSize(.mini)

                    Spacer(minLength: 2)
                }

                let verDesc = gp.lastVerifiedIP.isEmpty ? "待核验" : "\(gp.lastVerifiedCountry.isEmpty ? "" : "\(gp.lastVerifiedCountry) ")\(gp.lastVerifiedIP)"
                HStack(spacing: 6) {
                    Text("上游 \(up)")
                    Text("· 放行 \(gp.allowedCount)")
                    Text("· 拦截 \(gp.blockedCount)")
                    Text("· 出口 \(verDesc)")
                }
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)

                if gp.proxyLoopDetected {
                    Text("⚠️ 代理端口与安全闸门冲突 (:\(port))，请更换端口。")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(palette.danger)
                }

                if let drill = engine.guardDrillResult {
                    Text("\(drill.passed ? "✅" : "⚠") \(drill.detail) (\(drill.latencyMs)ms)")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(drill.passed ? palette.safe : palette.danger)
                } else if let bindMsg = engine.claudeGateBindFeedback {
                    Text(L10n.t(bindMsg))
                        .font(.system(size: 10))
                        .foregroundStyle(palette.tunnel)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, isCollapsed ? 7 : 10)
        .liquidGlassCard(
            accent: gp.running ? palette.safe : nil,
            tint: gp.running ? palette.safe.opacity(0.05) : nil,
            cornerRadius: 12
        )
    }
}

struct KillSwitchPauseControl: View {
    @ObservedObject var engine: MonitorEngine
    @Environment(\.appPalette) private var palette

    var body: some View {
        if engine.settings.killSwitchEnabled {
            if engine.isKillSwitchPaused {
                HStack(spacing: 4) {
                    Text(L10n.t(engine.killSwitchPauseRemainingText ?? "00:00"))
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.warning)
                    Button("恢复") {
                        engine.resumeKillSwitchImmediately()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(palette.safe)
                }
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(palette.warning.opacity(0.16))
                .clipShape(Capsule())
            } else {
                Menu {
                    Button("暂停 5 分钟（方便切节点）") {
                        engine.pauseKillSwitch(minutes: 5)
                    }
                    Button("暂停 15 分钟") {
                        engine.pauseKillSwitch(minutes: 15)
                    }
                    Button("暂停 30 分钟") {
                        engine.pauseKillSwitch(minutes: 30)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "pause.circle")
                            .font(.system(size: 9.5))
                        Text("暂停")
                            .font(.system(size: 9.5, weight: .medium))
                    }
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .liquidGlassPill()
                    .foregroundStyle(palette.textSecondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize(horizontal: true, vertical: false)
                .help("临时暂停断网拦截，方便手动切换代理节点，到期自动恢复")
            }
        }
    }
}

struct GlobalTrafficChartView: View {
    @Environment(\.appPalette) private var palette
    let history: [TrafficPoint]
    @Binding var mode: TrafficChartMode
    let peakBps: Double
    let speedInBps: Double
    let speedOutBps: Double
    let safeBps: Double
    let leakBps: Double
    var height: CGFloat = 42
    var compact: Bool = true

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Text(L10n.t(compact ? "总流量" : "最近流量趋势"))
                    .font(.system(size: compact ? 10 : 11.5, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)

                HStack(spacing: 2) {
                    ForEach(TrafficChartMode.allCases) { item in
                        let selected = mode == item
                        Button {
                            withAnimation(.easeOut(duration: 0.15)) {
                                mode = item
                            }
                        } label: {
                            Text(L10n.t(item.rawValue))
                                .font(.system(size: compact ? 8.5 : 9.5, weight: selected ? .semibold : .medium))
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule().fill(selected ? palette.tunnel.opacity(0.22) : Color.clear)
                                )
                                .foregroundStyle(selected ? palette.textPrimary : palette.textMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(1.5)
                .background(palette.pillBg)
                .clipShape(Capsule())

                Spacer(minLength: 4)

                Text("峰值 \(ByteFormatter.compactSpeed(peakBps))")
                    .font(.system(size: compact ? 9 : 10, design: .monospaced))
                    .foregroundStyle(palette.textMuted)

                if mode == .upDown {
                    HStack(spacing: 6) {
                        Text("↓\(ByteFormatter.compactSpeed(speedInBps))")
                            .foregroundStyle(palette.tunnel)
                        Text("↑\(ByteFormatter.compactSpeed(speedOutBps))")
                            .foregroundStyle(palette.safe)
                    }
                    .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold, design: .monospaced))
                } else {
                    HStack(spacing: 6) {
                        Text("走代理 \(ByteFormatter.compactSpeed(safeBps))")
                            .foregroundStyle(palette.safe)
                        Text("直连 \(ByteFormatter.compactSpeed(leakBps))")
                            .foregroundStyle(leakBps > 0 ? palette.danger : palette.textMuted)
                    }
                    .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold, design: .monospaced))
                }
            }

            if history.count >= 2 {
                Chart(history) { pt in
                    if mode == .upDown {
                        AreaMark(
                            x: .value("时间", pt.timestamp),
                            y: .value("下行", pt.bytesInPerSec)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [palette.tunnel.opacity(0.22), palette.tunnel.opacity(0.01)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        LineMark(
                            x: .value("时间", pt.timestamp),
                            y: .value("下行", pt.bytesInPerSec)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(palette.tunnel)
                        .lineStyle(StrokeStyle(lineWidth: 1.6))

                        LineMark(
                            x: .value("时间", pt.timestamp),
                            y: .value("上行", pt.bytesOutPerSec)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(palette.safe)
                        .lineStyle(StrokeStyle(lineWidth: 1.2))
                    } else {
                        AreaMark(
                            x: .value("时间", pt.timestamp),
                            y: .value("安全通道", pt.safeBytesPerSec)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [palette.safe.opacity(0.22), palette.safe.opacity(0.01)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        LineMark(
                            x: .value("时间", pt.timestamp),
                            y: .value("安全通道", pt.safeBytesPerSec)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(palette.safe)
                        .lineStyle(StrokeStyle(lineWidth: 1.6))

                        LineMark(
                            x: .value("时间", pt.timestamp),
                            y: .value("直连泄漏", pt.leakBytesPerSec)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(palette.danger)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                    }
                }
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: compact ? 2 : 3)) { value in
                        AxisValueLabel {
                            if let bps = value.as(Double.self) {
                                Text(L10n.t(ByteFormatter.compactSpeed(bps)))
                                    .font(.system(size: compact ? 8 : 9, design: .monospaced))
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                    }
                }
                .padding(.top, 2)
                .frame(height: height)
            }
        }
    }
}

struct SecurityHealthStrip: View {
    @ObservedObject var engine: MonitorEngine
    @Environment(\.appPalette) private var palette
    var compact: Bool = true
    var onJumpToTools: (() -> Void)? = nil

    private var baselineOk: Bool? {
        let hasBase = !engine.settings.expectedExitIP.isEmpty || !engine.settings.expectedExitCountry.isEmpty
        guard hasBase else { return nil }
        let anyMismatch = engine.snapshots.contains {
            $0.geoViolationMessage != nil || $0.exitIPDriftMessage != nil
        } || (engine.claudeProbe?.matchesExpected == false)
        return !anyMismatch
    }

    private var webRTCBadgeState: (state: CheckState, help: String) {
        if engine.snapshots.contains(where: \.hasWebRTCLeak) || engine.webRTCProbe?.status == .leaked {
            return (.alert, engine.webRTCProbe?.detail ?? "检测到 WebRTC / UDP 直连泄漏")
        }
        if let wp = engine.webRTCProbe, (wp.status == .safeProtected || wp.status == .safeBlocked) {
            return (.ok, wp.detail)
        }
        return (.off, "尚未完成 WebRTC STUN 探测")
    }

    var body: some View {
        HStack(spacing: compact ? 7 : 14) {
            checkPill(
                label: compact ? "断网防漏" : "断网防直连",
                state: engine.isKillSwitchEffectivelyActive ? .ok : (engine.isKillSwitchPaused ? .paused : .off)
            )
            if let baselineOk {
                checkPill(
                    label: compact ? "出口基准" : "基准校验",
                    state: baselineOk ? .ok : .alert
                )
            }
            checkPill(
                label: compact ? "WebRTC" : "WebRTC 防漏",
                state: webRTCBadgeState.state
            )
            .help(L10n.t(webRTCBadgeState.help))
            checkPill(
                label: compact ? "切网护航" : "休眠切网护航",
                state: engine.isGuardEscorting ? .active : .ok
            )

            Spacer(minLength: 4)

            if let onJumpToTools, let rep = engine.healthReport, rep.score < 85 {
                Button {
                    onJumpToTools()
                } label: {
                    Text("体检 \(rep.score)分·修复")
                        .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                        .foregroundStyle(palette.warning)
                        .padding(.horizontal, compact ? 6.5 : 9)
                        .padding(.vertical, compact ? 3 : 4.5)
                        .liquidGlassPill(tint: palette.warning.opacity(0.14))
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help("跳转到「工具 → 体检」查看扣分项与一键修复")
            }

            Button {
                engine.triggerQuickReverify()
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                    Text(L10n.t(compact ? "复检" : "网络卡顿？立即复检"))
                        .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(palette.tunnel)
                .padding(.horizontal, compact ? 7 : 10)
                .padding(.vertical, compact ? 3 : 4.5)
                .liquidGlassPill(tint: palette.tunnel.opacity(0.14))
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .help("立即核验代理端口、隧道及所有出口节点")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, compact ? 6.5 : 8.5)
        .liquidGlassCard(cornerRadius: 10)
    }

    private enum CheckState {
        case ok, paused, alert, active, off
    }

    private func checkPill(label: String, state: CheckState) -> some View {
        let info: (icon: String, color: Color) = {
            switch state {
            case .ok: return ("checkmark.circle.fill", palette.safe)
            case .paused: return ("clock.fill", palette.warning)
            case .alert: return ("xmark.circle.fill", palette.danger)
            case .active: return ("bolt.circle.fill", palette.tunnel)
            case .off: return ("circle", palette.textMuted)
            }
        }()
        return HStack(spacing: 3.5) {
            Image(systemName: info.icon)
                .font(.system(size: compact ? 9.5 : 11))
                .foregroundStyle(info.color)
            Text(L10n.t(label))
                .font(.system(size: compact ? 9.5 : 10.5, weight: .medium))
                .foregroundStyle(state == .off ? palette.textMuted : palette.textSecondary)
                .lineLimit(1)
        }
    }
}

struct AppMonitorRow: View {
    @Environment(\.appPalette) private var palette
    let snapshot: AppNetworkSnapshot
    let proxyHost: String
    let proxyPort: Int
    var proxyScheme: String = "socks5"
    let isExpanded: Bool
    var isRouteFocused: Bool = false
    let onToggleExpand: () -> Void
    let onInspectConnections: () -> Void
    let onResumeFrozen: () -> Void
    var onQuickRoute: (() -> Void)? = nil
    var onDisableStrictProxy: (() -> Void)? = nil

    @State private var confirmSafeRestart: Bool = false

    private var statusBadge: (text: String, color: Color) {
        if snapshot.isFrozen {
            return ("已冻结", palette.warning)
        }
        if snapshot.hasWebRTCLeak {
            return ("WebRTC泄漏!", palette.danger)
        }
        if snapshot.hasDirectLeak {
            return ("直连泄漏!", palette.danger)
        }
        if snapshot.exitIPDriftMessage != nil {
            return ("IP 漂移!", palette.danger)
        }
        if snapshot.geoViolationMessage != nil {
            return ("围栏违规!", palette.danger)
        }
        if snapshot.hasPartialTunnelWarning {
            return ("部分 TUN", palette.warning)
        }
        if snapshot.hasTunnelOnlyWarning {
            return ("仅 TUN", palette.warning)
        }
        if let route = snapshot.primaryRoute {
            return (route.shortLabel, palette.color(for: route))
        }
        if snapshot.isRunning {
            return ("空闲", palette.textSecondary)
        }
        return ("未运行", palette.textMuted)
    }

    private var statusBadgeTooltip: String {
        if snapshot.isFrozen { return "已冻结：检测到直连或换 IP，已暂停该应用保护账号，代理恢复后自动继续" }
        if snapshot.hasWebRTCLeak { return "WebRTC 泄漏：检测到 UDP 直连外网，建议在代理软件开启 TUN 与 UDP 转发" }
        if snapshot.hasDirectLeak { return "检测到直连外网，未走代理！请检查分流规则或开启断网保护" }
        if snapshot.exitIPDriftMessage != nil { return "IP 漂移：出口 IP 与锁定基准不一致，已触发锁 IP 保护" }
        if snapshot.geoViolationMessage != nil { return "地区不符：当前出口地区不在允许范围内" }
        if snapshot.hasPartialTunnelWarning {
            let explicitStr = snapshot.explicitProxyProcesses.joined(separator: "、")
            let tunStr = snapshot.tunProcesses.joined(separator: "、")
            return "部分连接已验证显式代理（\(explicitStr.isEmpty ? "主进程" : explicitStr)），另有原生组件或子进程（\(tunStr.isEmpty ? "辅助进程" : tunStr)）仍经 TUN 虚拟网卡转发，未发生公网直连"
        }
        if snapshot.hasTunnelOnlyWarning { return "整组应用当前仅走虚拟网卡，尚无连接通过本地代理端口验证，网络切换时可能有短暂直连风险" }
        if let route = snapshot.primaryRoute {
            switch route {
            case .proxyLock: return "端口锁定：正走本地代理端口，代理断开会立即停连，最稳妥"
            case .shadowrocketTUN: return "VPN TUN：流量经由虚拟网卡转发"
            case .aTrust: return "企业内网隧道"
            case .tailscale: return "Tailscale 隧道"
            case .localIPC: return "本机进程间通信"
            case .directLeak: return "直连外网"
            case .unknown: return "未知路由"
            }
        }
        return "监控就绪"
    }

    private var hasMetaAlert: Bool {
        snapshot.geoViolationMessage != nil || snapshot.exitIPDriftMessage != nil
    }

    private var subtitleText: String {
        var parts: [String] = []
        if let probe = snapshot.appExitProbe, ((probe.ip != nil && !probe.ip!.isEmpty) || (probe.country != nil && !probe.country!.isEmpty)) {
            let ipStr = probe.ip ?? ""
            let loc: String
            if let country = probe.country, !country.isEmpty {
                if let colo = probe.colo, !colo.isEmpty {
                    loc = "\(country)/\(colo)"
                } else {
                    loc = country
                }
            } else {
                loc = ""
            }
            if !ipStr.isEmpty {
                parts.append(loc.isEmpty ? ipStr : "\(ipStr) \(loc)")
            } else if !loc.isEmpty {
                parts.append(loc)
            }
        } else if !snapshot.isRunning {
            parts.append("未运行")
        }

        if snapshot.config.freezeOnExitIPChange {
            parts.append("IP锁")
        }
        let pol = snapshot.config.customPolicyName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pol.isEmpty {
            parts.append("策略 \(pol)")
        }
        if snapshot.config.hasCustomProxy {
            parts.append(":\(snapshot.config.customProxyPort)")
        }
        if !snapshot.isRunning, snapshot.appExitProbe?.ip == nil {
            let expected = snapshot.config.expectedCountries.trimmingCharacters(in: .whitespacesAndNewlines)
            if snapshot.config.hasGeoFenceRule, !expected.isEmpty {
                parts.append("期望 \(expected)")
            }
        } else if snapshot.isRunning && !snapshot.connections.isEmpty {
            parts.append("\(snapshot.connections.count)连接")
        }

        if parts.isEmpty {
            return snapshot.isRunning ? "空闲 · 0连接" : "未运行"
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let hasAlert = snapshot.hasDirectLeak || hasMetaAlert
        let rowBg: Color = {
            if hasAlert { return palette.danger.opacity(0.08) }
            if snapshot.isFrozen { return palette.warning.opacity(0.08) }
            if isRouteFocused { return palette.tunnel.opacity(0.06) }
            return Color.clear
        }()

        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggleExpand) {
                HStack(spacing: 9) {
                    AppIconView(
                        bundlePath: snapshot.config.bundlePath,
                        fallbackSymbol: snapshot.config.iconSymbol,
                        size: 26,
                        appNameHint: snapshot.config.name
                    )

                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 5) {
                            Text(L10n.t(snapshot.config.name))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(1)

                            if snapshot.config.isPriority {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(palette.warning)
                            }

                            if isRouteFocused {
                                Circle()
                                    .fill(palette.tunnel)
                                    .frame(width: 5, height: 5)
                                    .help("当前上方路线图正在追踪该应用")
                            }

                            Spacer(minLength: 4)

                            StatusBadge(text: statusBadge.text, color: statusBadge.color)
                                .help(L10n.t(statusBadgeTooltip))
                        }

                        HStack(spacing: 6) {
                            Text(L10n.t(subtitleText))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(hasMetaAlert ? palette.danger : palette.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Spacer(minLength: 4)

                            if snapshot.isRunning {
                                Text("↓\(ByteFormatter.compactSpeed(snapshot.speedInBps)) ↑\(ByteFormatter.compactSpeed(snapshot.speedOutBps))")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(palette.textSecondary)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider().opacity(0.16).padding(.horizontal, 10)
                expandedDetail
            }
        }
        .background(rowBg)
    }

    private var expandedDetail: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("\(snapshot.pids.count) 进程")
                Text("累计 \(ByteFormatter.total(snapshot.totalBytesIn + snapshot.totalBytesOut))")
                Text("\(snapshot.connections.count) 连接")
                Spacer()
                if let p = snapshot.appExitProbe, (p.ip != nil || p.country != nil) {
                    Text("\(p.ip ?? p.colo ?? "-") (\(p.country ?? "?"))")
                        .foregroundStyle(snapshot.geoViolationMessage == nil && snapshot.exitIPDriftMessage == nil ? palette.safe : palette.danger)
                }
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(palette.textSecondary)

            if let driftMsg = snapshot.exitIPDriftMessage {
                Text("🔒 \(driftMsg)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.danger)
            }

            if let geoMsg = snapshot.geoViolationMessage {
                Text("⚠️ \(geoMsg)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.danger)
            }

            if snapshot.history.count >= 2 {
                Chart(snapshot.history) { pt in
                    AreaMark(
                        x: .value("时间", pt.timestamp),
                        y: .value("下行", pt.bytesInPerSec)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(palette.tunnel.opacity(0.20))

                    LineMark(
                        x: .value("时间", pt.timestamp),
                        y: .value("下行", pt.bytesInPerSec)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(palette.tunnel)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))

                    LineMark(
                        x: .value("时间", pt.timestamp),
                        y: .value("上行", pt.bytesOutPerSec)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(palette.safe)
                    .lineStyle(StrokeStyle(lineWidth: 1.2))
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .frame(height: 36)
            }

            if !snapshot.connections.isEmpty {
                coverageSummaryCard
            }

            ForEach(snapshot.representativeConnections(limit: 4)) { conn in
                let rColor = palette.color(for: conn.routeKind)
                HStack(spacing: 6) {
                    Circle()
                        .fill(rColor)
                        .frame(width: 5, height: 5)
                    Text("\(conn.processName) → \(conn.remoteEndpoint)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Text(L10n.t(conn.routeKind.shortLabel))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(rColor)
                }
            }

            HStack(spacing: 10) {
                if snapshot.isFrozen {
                    Button("解除冻结", action: onResumeFrozen)
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.warning)
                }

                if let onQuickRoute {
                    Button(action: onQuickRoute) {
                        Label("换节点 / 改道", systemImage: "arrow.triangle.swap")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(palette.tunnel)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .liquidGlassPill(tint: palette.tunnel.opacity(0.10))
                    }
                    .buttonStyle(.plain)
                    .help("热切换代理节点、放开地区锁或一键改走默认代理")
                }

                if let bundlePath = snapshot.config.bundlePath,
                   FileManager.default.fileExists(atPath: bundlePath) {
                    let targetProxy = snapshot.config.resolvedProxy(globalHost: proxyHost, globalPort: proxyPort)
                    if snapshot.isRunning {
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                confirmSafeRestart.toggle()
                            }
                        } label: {
                            Label("带代理重启…", systemImage: "arrow.triangle.2.circlepath")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(confirmSafeRestart ? palette.warning : palette.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .liquidGlassPill(tint: confirmSafeRestart ? palette.warning.opacity(0.14) : nil)
                        }
                        .buttonStyle(.plain)
                        .help("关闭当前应用并附加 --proxy-server=socks5://\(targetProxy.host):\(targetProxy.port) 重启（点击后需二次确认）")
                    } else {
                        Button {
                            SystemCollectors.safeLaunchApp(
                                bundlePath: bundlePath,
                                proxyHost: targetProxy.host,
                                proxyPort: targetProxy.port,
                                scheme: proxyScheme
                            )
                        } label: {
                            Label("经 :\(targetProxy.port) 启动", systemImage: "play.circle")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.tunnel)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .liquidGlassPill(tint: palette.tunnel.opacity(0.10))
                        }
                        .buttonStyle(.plain)
                        .help("附加 --proxy-server=\(proxyScheme)://\(targetProxy.host):\(targetProxy.port) 启动该应用")
                    }
                }

                Spacer()

                if !snapshot.connections.isEmpty {
                    Button("全部连接 →", action: onInspectConnections)
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.tunnel)
                }
            }

            if confirmSafeRestart, snapshot.isRunning,
               let bundlePath = snapshot.config.bundlePath,
               FileManager.default.fileExists(atPath: bundlePath) {
                let targetProxy = snapshot.config.resolvedProxy(globalHost: proxyHost, globalPort: proxyPort)
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.warning)
                    Text("将关闭当前「\(snapshot.config.name)」并经 :\(targetProxy.port) 重启（未保存内容可能丢失）")
                        .font(.system(size: 10))
                        .foregroundStyle(palette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("取消") {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            confirmSafeRestart = false
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button("确认重启") {
                        confirmSafeRestart = false
                        SystemCollectors.safeLaunchApp(
                            bundlePath: bundlePath,
                            proxyHost: targetProxy.host,
                            proxyPort: targetProxy.port,
                            scheme: proxyScheme
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.warning)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .liquidGlassCard(accent: palette.warning, tint: palette.warning.opacity(0.10), cornerRadius: 9)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .onChange(of: isExpanded) { _, expanded in
            if !expanded {
                confirmSafeRestart = false
            }
        }
    }

    private var coverageSummaryCard: some View {
        let cfg = snapshot.config
        var configuredTags: [String] = []
        if cfg.requireExplicitProxy { configuredTags.append("严检") }
        if cfg.freezeOnExitIPChange { configuredTags.append("锁IP") }
        if !cfg.customPolicyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            configuredTags.append("策略 \(cfg.customPolicyName)")
        }
        if cfg.hasCustomProxy { configuredTags.append(":\(cfg.customProxyPort)") }
        let configuredText = configuredTags.isEmpty ? "TUN + 规则监控" : configuredTags.joined(separator: " · ")

        let explicitConns = snapshot.explicitProxyConnections
        let tunConns = snapshot.tunConnections
        let leakConns = snapshot.directLeakConnections
        let explicitProcs = snapshot.explicitProxyProcesses.joined(separator: ", ")
        let tunProcs = snapshot.tunProcesses.joined(separator: ", ")
        let leakProcs = snapshot.directLeakProcesses.joined(separator: ", ")

        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                Text("已配置:")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 68, alignment: .leading)
                Text(L10n.t(configuredText))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(alignment: .top, spacing: 6) {
                Text("已实际验证:")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(explicitConns.isEmpty ? palette.textMuted : palette.safe)
                    .frame(width: 68, alignment: .leading)
                Text(L10n.t(explicitConns.isEmpty
                     ? (cfg.requireExplicitProxy ? "0 条（暂无显式连入本地代理端口）" : "未要求显式端口")
                     : "\(explicitConns.count) 条显式代理 · \(explicitProcs)"))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(explicitConns.isEmpty ? palette.textMuted : palette.safe)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !tunConns.isEmpty || !leakConns.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Text("未覆盖连接:")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(!leakConns.isEmpty ? palette.danger : palette.warning)
                        .frame(width: 68, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        if !leakConns.isEmpty {
                            Text("直连泄漏 \(leakConns.count) 条 · \(leakProcs)")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(palette.danger)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !tunConns.isEmpty {
                            Text("仍走 TUN \(tunConns.count) 条 · \(tunProcs)")
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(cfg.requireExplicitProxy ? palette.warning : palette.tunnel)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            if snapshot.hasPartialTunnelWarning || snapshot.hasTunnelOnlyWarning {
                VStack(alignment: .leading, spacing: 5) {
                    Text("原生辅助组件通常使用系统原生网络框架，不会读取启动参数或终端代理环境变量，因此会继续通过 TUN 虚拟网卡转发。当前未发现公网直连，无需关闭 TUN 或强制重启主应用。")
                        .font(.system(size: 9.5))
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let onDisableStrictProxy {
                        Button("允许 TUN 兜底（关闭此应用严检）") {
                            onDisableStrictProxy()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill((palette.isDark ? Color.white : Color.black).opacity(0.04))
        )
    }
}

@MainActor
enum AppIconCache {
    private static var pathCache: [String: NSImage] = [:]
    private static var resolvedHintCache: [String: String] = [:]
    private static var missingHints: Set<String> = []
    private static var clientFormatCache: [RuleClientFormat: NSImage] = [:]

    static func clientIcon(for format: RuleClientFormat) -> NSImage? {
        if let cached = clientFormatCache[format] {
            return cached
        }
        if let installed = RuleGenerator.detectedClientApp(for: format) {
            let img = icon(forPath: installed.path)
            clientFormatCache[format] = img
            return img
        }
        let candidateFiles: [String] = {
            switch format {
            case .shadowrocket: return ["shadowrocket"]
            case .clash: return ["clash-verge", "clash"]
            case .surge: return ["surge"]
            case .quantumultX: return ["quantumultx"]
            case .loon: return ["loon"]
            case .surfboard: return ["surfboard"]
            case .singBox: return ["singbox"]
            }
        }()
        for name in candidateFiles {
            if let url = Bundle.main.resourceURL?.appendingPathComponent("ClientIcons/\(name).png"),
               let img = NSImage(contentsOf: url) {
                clientFormatCache[format] = img
                return img
            }
        }
        return nil
    }

    static let selfAppIcon: NSImage? = {
        if let icnsURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let img = NSImage(contentsOf: icnsURL) {
            return img
        }
        if Bundle.main.bundleURL.pathExtension == "app",
           let img = NSApp?.applicationIconImage {
            return img
        }
        return nil
    }()

    static func resolvedBundlePath(bundlePath: String?, hint: String?) -> String? {
        let fm = FileManager.default
        if let path = bundlePath, !path.isEmpty, fm.fileExists(atPath: path) {
            return path
        }
        guard let hint = hint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty else {
            return nil
        }
        if let cached = resolvedHintCache[hint] {
            return cached
        }
        if missingHints.contains(hint) {
            return nil
        }
        if let proxyMatch = SystemCollectors.resolveProxyAppPath(forName: hint) {
            resolvedHintCache[hint] = proxyMatch
            return proxyMatch
        }
        let homeApps = NSHomeDirectory() + "/Applications"
        for dir in ["/Applications", homeApps] {
            let candidate = "\(dir)/\(hint).app"
            if fm.fileExists(atPath: candidate) {
                resolvedHintCache[hint] = candidate
                return candidate
            }
        }
        missingHints.insert(hint)
        return nil
    }

    static func icon(forPath path: String) -> NSImage {
        if let cached = pathCache[path] {
            return cached
        }
        let img = NSWorkspace.shared.icon(forFile: path)
        pathCache[path] = img
        return img
    }
}

struct AppIconView: View {
    @Environment(\.appPalette) private var palette
    let bundlePath: String?
    let fallbackSymbol: String
    let size: CGFloat
    var appNameHint: String? = nil

    var body: some View {
        if let resolved = AppIconCache.resolvedBundlePath(bundlePath: bundlePath, hint: appNameHint) {
            Image(nsImage: AppIconCache.icon(forPath: resolved))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: fallbackSymbol)
                .font(.system(size: size * 0.62, weight: .semibold))
                .frame(width: size, height: size)
                .background(palette.tunnel.opacity(0.18))
                .foregroundStyle(palette.tunnel)
                .clipShape(RoundedRectangle(cornerRadius: max(4, size * 0.24), style: .continuous))
        }
    }
}

struct SelfAppIconView: View {
    @Environment(\.appPalette) private var palette
    let size: CGFloat
    var isAlert: Bool = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let appIcon = AppIconCache.selfAppIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            } else {
                Image(nsImage: MenuBarIconRenderer.image(frameIndex: 2, isAlert: isAlert))
                    .renderingMode(.template)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size * 0.82, height: size * 0.82)
                    .frame(width: size, height: size)
                    .foregroundStyle(palette.textPrimary)
            }

            if isAlert {
                Circle()
                    .fill(palette.danger)
                    .frame(width: max(6, size * 0.26), height: max(6, size * 0.26))
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.85), lineWidth: 1)
                    )
                    .offset(x: 2, y: -2)
            }
        }
    }
}

struct ProxyClientIconView: View {
    @Environment(\.appPalette) private var palette
    let format: RuleClientFormat
    let size: CGFloat

    var body: some View {
        if let img = AppIconCache.clientIcon(for: format) {
            Image(nsImage: img)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: max(3, size * 0.24), style: .continuous))
        } else {
            Image(systemName: "network")
                .font(.system(size: size * 0.65, weight: .semibold))
                .frame(width: size, height: size)
                .background(palette.tunnel.opacity(0.18))
                .foregroundStyle(palette.tunnel)
                .clipShape(RoundedRectangle(cornerRadius: max(3, size * 0.24), style: .continuous))
        }
    }
}

struct HelpGlossaryPopoverView: View {
    @Environment(\.appPalette) private var palette
    var onReopenOnboarding: () -> Void = {}
    var onOpenAbout: (() -> Void)? = nil
    var onOpenFeedback: (() -> Void)? = nil

    private let items: [(title: String, detail: String)] = [
        ("端口锁定（最稳）", "应用强制走本地代理端口，代理一断立刻停连，绝不回退直连。"),
        ("部分 TUN（黄色预警）", "主进程或终端已走本地代理端口，但部分原生辅助组件仍走 TUN 虚拟网卡，未发生公网直连，无需关闭 TUN。"),
        ("仅 TUN（黄色预警）", "整组应用当前只通过虚拟网卡转发，未锁定代理端口；网络切换瞬间可能有短暂直连风险。"),
        ("严检", "强制应用走本地代理端口；端口断开时立即触发断网保护。"),
        ("锁IP", "出口 IP 一旦变化就触发保护（哪怕仍在同一国家），适合 Claude 等风控严格的应用。"),
        ("断网保护", "检测到直连或换 IP 时自动暂停或退出应用，网络恢复后自动继续。")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("新手引导 & 名词说明", systemImage: "questionmark.circle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Button("打开配置向导") {
                    onReopenOnboarding()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.tunnel)
                .controlSize(.mini)
            }

            Divider().opacity(0.25)

            ForEach(items, id: \.title) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t(item.title))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.tunnel)
                    Text(L10n.t(item.detail))
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider().opacity(0.22)

            HStack(spacing: 8) {
                if let onOpenAbout {
                    Button {
                        onOpenAbout()
                    } label: {
                        Label("关于与更新", systemImage: "info.circle")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                if let onOpenFeedback {
                    Button {
                        onOpenFeedback()
                    } label: {
                        Label("反馈问题", systemImage: "envelope")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                Spacer()

                Button {
                    NSWorkspace.shared.open(UpdateManager.repoURL)
                } label: {
                    HStack(spacing: 4) {
                        GitHubIconView(size: 11)
                        Text("GitHub")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(palette.textSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(width: 340)
    }
}
