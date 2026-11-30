import AppKit
import Charts
import SwiftUI

struct OverviewTabView: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.appPalette) private var palette
    let onJumpToConnections: (String) -> Void
    @State private var expandedAppId: String? = nil

    var body: some View {
        ScrollView {
            VStack(spacing: 9) {
                killSwitchControlBar

                if !engine.frozenApps.isEmpty {
                    frozenBanner
                }

                heroDashboardCard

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

                let maxTraffic = max(1.0, engine.snapshots.map { Double($0.totalBytesIn + $0.totalBytesOut) }.max() ?? 1.0)
                ForEach(engine.snapshots) { snapshot in
                    AppSnapshotCard(
                        snapshot: snapshot,
                        maxAppBytes: maxTraffic,
                        proxyHost: engine.tunnelHealth.detectedProxyHost,
                        proxyPort: engine.tunnelHealth.detectedProxyPort,
                        isExpanded: expandedAppId == snapshot.id,
                        onToggleExpand: {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                expandedAppId = (expandedAppId == snapshot.id) ? nil : snapshot.id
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
            .padding(11)
        }
    }

    private var killSwitchControlBar: some View {
        let enabled = engine.settings.killSwitchEnabled
        let accent = enabled ? palette.safe : palette.textMuted
        return HStack(spacing: 8) {
            Image(systemName: enabled ? "lock.shield.fill" : "shield.slash")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(enabled ? palette.safe : palette.textSecondary)

            Text("断网保护")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.textPrimary)

            Text(enabled ? engine.settings.killSwitchAction.shortLabel : "仅监控")
                .font(.system(size: 10, weight: .medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(enabled ? palette.safe.opacity(0.18) : palette.pillBg)
                .foregroundStyle(enabled ? palette.safe : palette.textSecondary)
                .clipShape(Capsule())

            Spacer()

            Toggle("", isOn: Binding(
                get: { engine.settings.killSwitchEnabled },
                set: { val in
                    var s = engine.settings
                    s.killSwitchEnabled = val
                    engine.updateSettings(s)
                    if !val { engine.resumeAllFrozenApps() }
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .liquidGlassCard(accent: enabled ? accent : nil, tint: enabled ? accent.opacity(0.08) : nil)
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

    private var heroDashboardCard: some View {
        let focusSnap = engine.snapshots.first(where: { $0.config.isPriority }) ?? engine.snapshots.first
        let probe = engine.claudeProbe
        let hasBaseline = !engine.settings.expectedExitIP.isEmpty || !engine.settings.expectedExitCountry.isEmpty
        let isMatch = probe?.matchesExpected

        let cardAccent: Color = {
            if focusSnap?.hasDirectLeak == true || focusSnap?.geoViolationMessage != nil || focusSnap?.exitIPDriftMessage != nil || isMatch == false {
                return palette.danger
            }
            if !engine.tunnelHealth.proxyPortOpen { return palette.warning }
            return palette.safe
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                AppIconView(
                    bundlePath: focusSnap?.config.bundlePath,
                    fallbackSymbol: focusSnap?.config.iconSymbol ?? "sparkles",
                    size: 24
                )

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(probe?.ip ?? (probe?.error != nil ? "代理离线" : "探测中..."))
                            .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(isMatch == false ? palette.danger : palette.textPrimary)
                        if let probe, probe.ip != nil {
                            Text("\(probe.country ?? "?")/\(probe.colo ?? "-") · \(probe.latencyMs ?? 0)ms")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(palette.textSecondary)
                        }
                    }

                    HStack(spacing: 6) {
                        miniPill(
                            text: engine.tunnelHealth.claudeSettingsBound ? "CLI 已锁" : "CLI 未锁",
                            color: engine.tunnelHealth.claudeSettingsBound ? palette.safe : palette.textSecondary
                        )
                        miniPill(
                            text: focusSnap?.hasDirectLeak == true ? "直连泄漏!" : "0 泄漏",
                            color: focusSnap?.hasDirectLeak == true ? palette.danger : palette.safe
                        )
                        if hasBaseline {
                            miniPill(text: "基准已锁", color: palette.tunnel)
                        }
                    }
                }

                Spacer()

                HStack(spacing: 4) {
                    if probe?.ip != nil {
                        Button {
                            engine.lockCurrentExitAsBaseline()
                        } label: {
                            Text(hasBaseline ? "更新" : "锁IP")
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3.5)
                                .liquidGlassPill()
                                .foregroundStyle(palette.textPrimary)
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        Task { await engine.runExitProbes() }
                    } label: {
                        Text(engine.isProbing ? "..." : "测速")
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .liquidGlassPill(tint: cardAccent.opacity(0.24))
                            .foregroundStyle(cardAccent)
                    }
                    .buttonStyle(.plain)
                    .disabled(engine.isProbing)
                }
            }

            HStack {
                Text("总流量")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
                Spacer()
                HStack(spacing: 8) {
                    Text("↓ \(ByteFormatter.speed(engine.totalSpeedInBps))")
                        .foregroundStyle(palette.tunnel)
                    Text("↑ \(ByteFormatter.speed(engine.totalSpeedOutBps))")
                        .foregroundStyle(palette.safe)
                }
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
            }

            if engine.globalHistory.count >= 2 {
                Chart(engine.globalHistory) { pt in
                    AreaMark(
                        x: .value("时间", pt.timestamp),
                        y: .value("下行", pt.bytesInPerSec)
                    )
                    .foregroundStyle(
                        LinearGradient(
                            colors: [palette.tunnel.opacity(0.30), palette.tunnel.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    LineMark(
                        x: .value("时间", pt.timestamp),
                        y: .value("下行", pt.bytesInPerSec)
                    )
                    .foregroundStyle(palette.tunnel)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))

                    LineMark(
                        x: .value("时间", pt.timestamp),
                        y: .value("上行", pt.bytesOutPerSec)
                    )
                    .foregroundStyle(palette.safe)
                    .lineStyle(StrokeStyle(lineWidth: 1.2))
                }
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 2)) { value in
                        AxisValueLabel {
                            if let bps = value.as(Double.self) {
                                Text(ByteFormatter.compactSpeed(bps))
                                    .font(.system(size: 8, design: .monospaced))
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                    }
                }
                .frame(height: 44)
            }
        }
        .padding(10)
        .liquidGlassCard(accent: cardAccent, tint: cardAccent.opacity(0.08))
    }

    private func miniPill(text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.16))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

private struct AppSnapshotCard: View {
    @Environment(\.appPalette) private var palette
    let snapshot: AppNetworkSnapshot
    let maxAppBytes: Double
    let proxyHost: String
    let proxyPort: Int
    let isExpanded: Bool
    let onToggleExpand: () -> Void
    let onInspectConnections: () -> Void
    let onResumeFrozen: () -> Void

    private var statusBadge: (text: String, color: Color) {
        if snapshot.isFrozen {
            return ("已冻结", palette.warning)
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

    var body: some View {
        let totalAppBytes = Double(snapshot.totalBytesIn + snapshot.totalBytesOut)
        let ratio = min(1.0, max(0.0, totalAppBytes / maxAppBytes))
        let hasAlert = snapshot.hasDirectLeak || snapshot.geoViolationMessage != nil || snapshot.exitIPDriftMessage != nil

        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggleExpand) {
                VStack(spacing: 4) {
                    HStack(spacing: 8) {
                        AppIconView(
                            bundlePath: snapshot.config.bundlePath,
                            fallbackSymbol: snapshot.config.iconSymbol,
                            size: 22
                        )

                        Text(snapshot.config.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)

                        if snapshot.config.isPriority {
                            Image(systemName: "star.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(palette.warning)
                        }
                        if snapshot.config.protectWithKillSwitch {
                            Image(systemName: "lock.shield")
                                .font(.system(size: 9))
                                .foregroundStyle(palette.safe)
                        }
                        if snapshot.config.freezeOnExitIPChange {
                            let ipOk = snapshot.exitIPDriftMessage == nil
                            Text("IP锁")
                                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background((ipOk ? palette.tunnel : palette.danger).opacity(0.18))
                                .foregroundStyle(ipOk ? palette.tunnel : palette.danger)
                                .clipShape(Capsule())
                        }
                        if snapshot.config.hasGeoFenceRule {
                            let geoOk = snapshot.geoViolationMessage == nil
                            Text(geoOk ? (snapshot.config.expectedCountries.isEmpty ? "IP✓" : "\(snapshot.config.expectedCountries)✓") : "违规")
                                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background((geoOk ? palette.safe : palette.danger).opacity(0.18))
                                .foregroundStyle(geoOk ? palette.safe : palette.danger)
                                .clipShape(Capsule())
                        }

                        Spacer()

                        if snapshot.isRunning {
                            Text("↓\(ByteFormatter.compactSpeed(snapshot.speedInBps)) ↑\(ByteFormatter.compactSpeed(snapshot.speedOutBps))")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(palette.textSecondary)
                        }

                        StatusBadge(text: statusBadge.text, color: statusBadge.color)
                    }

                    if totalAppBytes > 0 {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(palette.pillBg)
                                    .frame(height: 2)
                                Capsule()
                                    .fill(statusBadge.color.opacity(0.85))
                                    .frame(width: max(4, geo.size.width * ratio), height: 2)
                            }
                        }
                        .frame(height: 2)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider().opacity(0.20).padding(.horizontal, 10)
                expandedDetail
            }
        }
        .liquidGlassCard(
            accent: hasAlert ? palette.danger : (snapshot.isFrozen ? palette.warning : nil),
            tint: hasAlert ? palette.danger.opacity(0.08) : nil,
            cornerRadius: 11
        )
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
                    .foregroundStyle(palette.tunnel.opacity(0.22))

                    LineMark(
                        x: .value("时间", pt.timestamp),
                        y: .value("下行", pt.bytesInPerSec)
                    )
                    .foregroundStyle(palette.tunnel)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))

                    LineMark(
                        x: .value("时间", pt.timestamp),
                        y: .value("上行", pt.bytesOutPerSec)
                    )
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
                    Button("🛡️ 锁端口重启") {
                        SystemCollectors.safeLaunchApp(
                            bundlePath: bundlePath,
                            proxyHost: proxyHost,
                            proxyPort: proxyPort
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

struct AppIconView: View {
    @Environment(\.appPalette) private var palette
    let bundlePath: String?
    let fallbackSymbol: String
    let size: CGFloat

    var body: some View {
        if let path = bundlePath, FileManager.default.fileExists(atPath: path) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: fallbackSymbol)
                .font(.system(size: size * 0.62, weight: .semibold))
                .frame(width: size, height: size)
                .background(palette.tunnel.opacity(0.18))
                .foregroundStyle(palette.tunnel)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}
