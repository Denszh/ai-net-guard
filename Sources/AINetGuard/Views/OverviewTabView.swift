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
    let onJumpToConnections: (String) -> Void
    @AppStorage("dismissedClaudeOnboarding") private var dismissedClaudeOnboarding: Bool = false
    @State private var expandedAppId: String? = nil
    @State private var selectedRouteAppId: String? = nil
    @State private var highlightedRouteAppId: String? = nil
    @State private var trafficChartMode: TrafficChartMode = .upDown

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

                if shouldShowClaudeOnboarding {
                    claudeOnboardingCard
                }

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
                                    onJumpToConnections(snapshot.id)
                                },
                                onResumeFrozen: {
                                    engine.resumeFrozenApp(appId: snapshot.id)
                                }
                            )
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .liquidGlassCard(cornerRadius: 12)
                }

                SecurityHealthStrip(engine: engine, compact: true)
            }
            .padding(11)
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
            Text(notice)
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

    private var shouldShowClaudeOnboarding: Bool {
        if engine.claudeSetupFeedback != nil {
            return true
        }
        guard !dismissedClaudeOnboarding else { return false }
        let claudeApp = engine.settings.monitoredApps.first(where: { $0.id == "claude" })
        let claudeLocked = claudeApp?.freezeOnExitIPChange ?? false
        return !engine.settings.killSwitchEnabled
            || engine.settings.expectedExitIP.isEmpty
            || !engine.tunnelHealth.claudeSettingsBound
            || !claudeLocked
    }

    private var claudeOnboardingCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.tunnel)
                Text("Claude 防封环境引导（静态 ISP + 换 IP 自动冻结）")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Button {
                    engine.claudeSetupFeedback = nil
                    dismissedClaudeOnboarding = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(palette.textMuted)
                }
                .buttonStyle(.plain)
                .help("关闭引导卡片")
            }

            Text(engine.claudeSetupFeedback ?? "Claude 需固定静态住宅/ISP 出口且禁止频繁换 IP。点击一键配置将检测出口 ISP 质量、锁定基准 IP、启用换 IP 断网锁并死绑 Claude CLI。")
                .font(.system(size: 10))
                .foregroundStyle(engine.claudeSetupFeedback != nil ? palette.tunnel : palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    Task { await engine.runOneClickClaudeSetup() }
                } label: {
                    if engine.isRunningClaudeSetup {
                        Text("正在检测 ISP 与配置…")
                    } else {
                        Label("一键配置 Claude 防封", systemImage: "bolt.shield.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.tunnel)
                .controlSize(.mini)
                .disabled(engine.isRunningClaudeSetup)

                Button {
                    let prompt = AgentPromptBuilder.claudeOnboardingPrompt(
                        health: engine.tunnelHealth,
                        settings: engine.settings,
                        probe: engine.claudeProbe
                    )
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(prompt, forType: .string)
                    engine.claudeSetupFeedback = "已复制 Claude 防封引导 Prompt，直接粘贴给你的 Agent（Claude / Cursor / Antigravity）即可自动完成检测与配置。"
                } label: {
                    Label("复制给 Agent 代配", systemImage: "sparkles")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .liquidGlassCard(accent: palette.tunnel, tint: palette.tunnel.opacity(0.08))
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
            if engine.isKillSwitchPaused || !engine.tunnelHealth.proxyPortOpen {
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

                Text(effectivelyActive ? engine.settings.killSwitchAction.shortLabel : (engine.isKillSwitchPaused ? "已暂停" : "仅监控"))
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

                if probe?.ip != nil {
                    Button {
                        engine.lockCurrentExitAsBaseline()
                    } label: {
                        Text(hasBaseline ? "换固定IP" : "固定IP")
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 3)
                            .liquidGlassPill()
                            .foregroundStyle(palette.textPrimary)
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("记住当前出口 IP，一旦代理切节点或 IP 突然变动就自动告警/拦截")
                }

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
}

struct KillSwitchPauseControl: View {
    @ObservedObject var engine: MonitorEngine
    @Environment(\.appPalette) private var palette

    var body: some View {
        if engine.settings.killSwitchEnabled {
            if engine.isKillSwitchPaused {
                HStack(spacing: 4) {
                    Text(engine.killSwitchPauseRemainingText ?? "00:00")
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
                Text(compact ? "总流量" : "最近流量趋势")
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
                            Text(item.rawValue)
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
                                Text(ByteFormatter.compactSpeed(bps))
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
            checkPill(
                label: compact ? "固定IP" : "固定出口 IP",
                state: baselineOk.map { $0 ? .ok : .alert } ?? .off
            )
            checkPill(
                label: compact ? "WebRTC" : "WebRTC 防漏",
                state: webRTCBadgeState.state
            )
            .help(webRTCBadgeState.help)
            checkPill(
                label: compact ? "切网护航" : "休眠切网护航",
                state: engine.isGuardEscorting ? .active : .ok
            )

            Spacer(minLength: 4)

            Button {
                engine.triggerQuickReverify()
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                    Text(compact ? "复检" : "网络卡顿？立即复检")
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
            Text(label)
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
    let isExpanded: Bool
    var isRouteFocused: Bool = false
    let onToggleExpand: () -> Void
    let onInspectConnections: () -> Void
    let onResumeFrozen: () -> Void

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

    private var hasMetaAlert: Bool {
        snapshot.geoViolationMessage != nil || snapshot.exitIPDriftMessage != nil
    }

    private var subtitleText: String {
        var parts: [String] = []
        if let probe = snapshot.appExitProbe, let ip = probe.ip, !ip.isEmpty {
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
            parts.append(loc.isEmpty ? ip : "\(ip) \(loc)")
        } else if !snapshot.isRunning {
            parts.append("未运行")
        }

        if snapshot.config.freezeOnExitIPChange {
            parts.append("IP锁")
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
                            Text(snapshot.config.name)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(1)

                            if snapshot.config.isPriority {
                                Image(systemName: "star.fill")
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
                        }

                        HStack(spacing: 6) {
                            Text(subtitleText)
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
                if let p = snapshot.appExitProbe, let ip = p.ip {
                    Text("\(ip) (\(p.country ?? "?"))")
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

            ForEach(snapshot.connections.prefix(3)) { conn in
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
                    Text(conn.routeKind.shortLabel)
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

                if let bundlePath = snapshot.config.bundlePath,
                   FileManager.default.fileExists(atPath: bundlePath) {
                    let targetProxy = snapshot.config.resolvedProxy(globalHost: proxyHost, globalPort: proxyPort)
                    Button("🛡️ 锁端口(:\(targetProxy.port))重启") {
                        SystemCollectors.safeLaunchApp(
                            bundlePath: bundlePath,
                            proxyHost: targetProxy.host,
                            proxyPort: targetProxy.port
                        )
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.safe)
                }

                Spacer()

                if !snapshot.connections.isEmpty {
                    Button("全部连接 →", action: onInspectConnections)
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.tunnel)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

@MainActor
enum AppIconCache {
    private static var pathCache: [String: NSImage] = [:]
    private static var resolvedHintCache: [String: String] = [:]
    private static var missingHints: Set<String> = []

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
