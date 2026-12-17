import SwiftUI

struct NetworkRouteMapView: View {
    @Environment(\.appPalette) private var palette

    let snapshots: [AppNetworkSnapshot]
    let allSnapshots: [AppNetworkSnapshot]
    let tunnelHealth: TunnelHealth
    let fallbackProbe: ExitProbeResult?
    let hasBaseline: Bool
    let isProbing: Bool
    let webRTCProbe: WebRTCProbeResult?
    @Binding var highlightedAppId: String?
    var compact: Bool = true
    var isVisible: Bool = true
    var onSelectApp: ((String) -> Void)? = nil
    let onProbeNow: () -> Void

    private var displayedSnapshots: [AppNetworkSnapshot] {
        Array(snapshots.prefix(4))
    }

    private var effectiveHighlightedId: String? {
        guard let id = highlightedAppId,
              displayedSnapshots.contains(where: { $0.id == id }) else {
            return nil
        }
        return id
    }

    private var primarySnapshot: AppNetworkSnapshot? {
        if let id = effectiveHighlightedId,
           let match = displayedSnapshots.first(where: { $0.id == id }) {
            return match
        }
        return displayedSnapshots.first
    }

    private var isProxyOnline: Bool {
        tunnelHealth.proxyPortOpen || displayedSnapshots.contains(where: { $0.primaryRoute == .shadowrocketTUN })
    }

    private var hasAnyLeak: Bool {
        displayedSnapshots.contains(where: { $0.hasDirectLeak || $0.hasWebRTCLeak })
    }

    private var webRTCLeaked: Bool {
        webRTCProbe?.status == .leaked || displayedSnapshots.contains(where: \.hasWebRTCLeak)
    }

    private var bestLatencyInfo: (text: String, color: Color)? {
        let prioritized: [ExitProbeResult] = {
            if let focused = primarySnapshot?.appExitProbe {
                return [focused] + displayedSnapshots.compactMap { $0.appExitProbe }
            }
            return displayedSnapshots.compactMap { $0.appExitProbe }
        }() + (fallbackProbe.map { [$0] } ?? [])

        guard let target = prioritized.first(where: { $0.ip != nil && $0.latencyMs != nil }),
              let ms = target.latencyMs else {
            return nil
        }
        let q = LatencyQuality.classify(ms: ms)
        let color: Color = {
            switch q {
            case .fast: return palette.safe
            case .moderate: return palette.warning
            case .slow: return palette.danger
            }
        }()
        return ("\(ms)ms · \(q.label)", color)
    }

    private func resolvedPort(for snap: AppNetworkSnapshot?) -> Int {
        guard let cfg = snap?.config else {
            return tunnelHealth.detectedProxyPort
        }
        return cfg.resolvedProxy(
            globalHost: tunnelHealth.detectedProxyHost,
            globalPort: tunnelHealth.detectedProxyPort
        ).port
    }

    private func statusInfo(for snap: AppNetworkSnapshot) -> (text: String, color: Color) {
        if snap.isFrozen { return ("已冻结", palette.warning) }
        if snap.hasWebRTCLeak { return ("WebRTC泄漏!", palette.danger) }
        if snap.hasDirectLeak { return ("直连泄漏!", palette.danger) }
        if snap.exitIPDriftMessage != nil { return ("IP 漂移!", palette.danger) }
        if snap.geoViolationMessage != nil { return ("围栏违规!", palette.danger) }
        if snap.hasPartialTunnelWarning { return ("部分 TUN", palette.warning) }
        if snap.hasTunnelOnlyWarning { return ("仅 TUN", palette.warning) }
        if let route = snap.primaryRoute { return (route.shortLabel, palette.color(for: route)) }
        if snap.isRunning { return ("待机", palette.textSecondary) }
        return ("未运行", palette.textMuted)
    }

    private func hasWarningOrLeak(for snap: AppNetworkSnapshot) -> Bool {
        let probe = snap.appExitProbe ?? fallbackProbe
        let matchFail = (snap.config.id == "claude" && probe?.matchesExpected == false)
        return snap.hasDirectLeak
            || snap.hasWebRTCLeak
            || snap.geoViolationMessage != nil
            || snap.exitIPDriftMessage != nil
            || matchFail
    }

    private func laneAccentColor(at index: Int, for snap: AppNetworkSnapshot) -> Color {
        if hasWarningOrLeak(for: snap) {
            return palette.danger
        }
        let slot = index % 4
        switch slot {
        case 0:
            return palette.isDark
                ? Color(red: 0.38, green: 0.78, blue: 1.0)
                : Color(red: 0.04, green: 0.52, blue: 1.0)
        case 1:
            return palette.safe
        case 2:
            return palette.intranet
        default:
            return palette.tailscale
        }
    }

    private func isFlowing(for snap: AppNetworkSnapshot) -> Bool {
        let hasTraffic = (snap.speedInBps + snap.speedOutBps) > 80
        let hasActiveRoute = snap.primaryRoute == .proxyLock
            || snap.primaryRoute == .shadowrocketTUN
            || !snap.connections.isEmpty
        return snap.isRunning && !snap.isFrozen && (hasTraffic || hasActiveRoute)
    }

    private func toggleHighlight(for snapId: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            highlightedAppId = (effectiveHighlightedId == snapId) ? nil : snapId
        }
        onSelectApp?(snapId)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 10) {
            headerRow

            if !compact && allSnapshots.count > 1, let onSelectApp {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(allSnapshots) { item in
                            let isHighlighted = effectiveHighlightedId == item.id
                            let inTopology = displayedSnapshots.contains(where: { $0.id == item.id })
                            Button {
                                onSelectApp(item.id)
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    highlightedAppId = (effectiveHighlightedId == item.id) ? nil : item.id
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    AppIconView(
                                        bundlePath: item.config.bundlePath,
                                        fallbackSymbol: item.config.iconSymbol,
                                        size: 13,
                                        appNameHint: item.config.name
                                    )
                                    Text(L10n.t(item.config.name))
                                        .font(.system(size: 10.5, weight: (isHighlighted || inTopology) ? .semibold : .medium))
                                        .lineLimit(1)
                                    if item.config.isPriority {
                                        Image(systemName: "pin.fill")
                                            .font(.system(size: 7.5))
                                            .foregroundStyle(palette.warning)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule()
                                        .fill(isHighlighted ? palette.tunnel.opacity(0.28) : (inTopology ? palette.tunnel.opacity(0.14) : palette.pillBg))
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            isHighlighted ? palette.tunnel.opacity(0.75) : Color.clear,
                                            lineWidth: 0.8
                                        )
                                )
                                .foregroundStyle((isHighlighted || inTopology) ? palette.textPrimary : palette.textSecondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            topologySection
        }
        .help(L10n.t(compact ? "点击左侧应用或右侧出口可高亮跟踪单条完整链路，再次点击恢复全部" : ""))
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            Text("连接路径")
                .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold))
                .foregroundStyle(palette.textSecondary)

            if let hid = effectiveHighlightedId,
               let idx = displayedSnapshots.firstIndex(where: { $0.id == hid }) {
                let snap = displayedSnapshots[idx]
                let accent = laneAccentColor(at: idx, for: snap)
                let probe = snap.appExitProbe ?? fallbackProbe
                let regionTag = (probe?.ip != nil || probe?.country != nil) ? "\(probe?.country ?? "?")/\(probe?.colo ?? "-")" : statusInfo(for: snap).text

                Text("\(snap.config.name) → \(regionTag)")
                    .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(accent.opacity(0.16))
                    .foregroundStyle(accent)
                    .clipShape(Capsule())

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        highlightedAppId = nil
                    }
                } label: {
                    Text("显示全部")
                        .font(.system(size: compact ? 9 : 10, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2)
                        .background(palette.pillBg)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("取消单条高亮，恢复显示所有链路")
            } else if displayedSnapshots.count > 1 {
                let badgeColor = hasAnyLeak ? palette.danger : palette.tunnel
                Text("\(displayedSnapshots.count) 条实时分流")
                    .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(badgeColor.opacity(0.16))
                    .foregroundStyle(badgeColor)
                    .clipShape(Capsule())
            } else if let first = primarySnapshot {
                let st = statusInfo(for: first)
                Text("\(first.config.name) · \(st.text)")
                    .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(st.color.opacity(0.16))
                    .foregroundStyle(st.color)
                    .clipShape(Capsule())
            }

            if webRTCLeaked {
                Text("WebRTC 泄漏!")
                    .font(.system(size: compact ? 9 : 10, weight: .bold))
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.danger.opacity(0.18))
                    .foregroundStyle(palette.danger)
                    .clipShape(Capsule())
            }

            Spacer(minLength: 4)

            if isProbing {
                HStack(spacing: 4) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("探测中")
                        .font(.system(size: compact ? 9.5 : 10.5))
                        .foregroundStyle(palette.textSecondary)
                }
            } else if let latency = bestLatencyInfo {
                Button(action: onProbeNow) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(latency.color)
                            .frame(width: 5.5, height: 5.5)
                        Text(L10n.t(latency.text))
                            .font(.system(size: compact ? 10 : 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(latency.color)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(latency.color.opacity(0.14))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("端到端单次请求往返延迟（已剔除冷启动 TLS 握手；点击重新测速并核验出口与 WebRTC）")
            } else {
                Button(action: onProbeNow) {
                    Label("测速", systemImage: "speedometer")
                        .font(.system(size: compact ? 10 : 10.5, weight: .semibold))
                        .foregroundStyle(palette.tunnel)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(palette.tunnel.opacity(0.16))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var topologySection: some View {
        let list = displayedSnapshots
        let count = max(1, list.count)
        let laneHeight: CGFloat = compact ? 36 : 44
        let laneSpacing: CGFloat = compact ? 6 : 8
        let totalHeight = CGFloat(count) * laneHeight + CGFloat(max(0, count - 1)) * laneSpacing
        let focusedId = effectiveHighlightedId

        let anyLaneAnimated: Bool = {
            if list.isEmpty { return isProxyOnline }
            return list.contains { snap in
                if let focusedId, snap.id != focusedId { return false }
                return isFlowing(for: snap) || snap.hasDirectLeak || snap.hasWebRTCLeak
            }
        }()

        return TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isVisible || !anyLaneAnimated)) { context in
            let now = context.date.timeIntervalSinceReferenceDate

            let states: [RouteLaneRuntime] = list.enumerated().map { idx, snap in
                let isFocused = (focusedId == nil) || (focusedId == snap.id)
                let isExplicitFocus = (focusedId == snap.id)
                let accent = laneAccentColor(at: idx, for: snap)
                let hasLeak = snap.hasDirectLeak || snap.hasWebRTCLeak
                let active = snap.isRunning && !hasLeak && isProxyOnline
                let flowing = (isFlowing(for: snap) || hasLeak) && isFocused
                let appProbe = snap.appExitProbe ?? fallbackProbe
                let rightActive = isProxyOnline && (appProbe?.ip != nil || appProbe?.country != nil) && !hasLeak

                let rate = isExplicitFocus ? 0.62 : 0.46
                let stagger = Double(idx) / Double(max(1, count))
                let rawU = (now * rate + stagger).truncatingRemainder(dividingBy: 1.0)
                let cycleU = rawU < 0 ? rawU + 1.0 : rawU

                return RouteLaneRuntime(
                    id: snap.id,
                    color: accent,
                    isActiveLeft: active,
                    isActiveRight: rightActive,
                    isLeak: hasLeak,
                    isFlowing: flowing,
                    isExplicitFocus: isExplicitFocus,
                    isDimmed: focusedId != nil && focusedId != snap.id,
                    cycleProgress: cycleU
                )
            }

            let leftDescriptors: [RouteLaneDescriptor] = states.isEmpty
                ? [RouteLaneDescriptor(color: palette.textMuted, isAnimated: false, isLeak: false, isActive: isProxyOnline, isExplicitFocus: false, isDimmed: false, stageProgress: 0)]
                : states.map { st in
                    let inLeft = st.isFlowing && st.cycleProgress <= 0.44
                    let stageT = inLeft ? min(1.0, st.cycleProgress / 0.42) : 0
                    return RouteLaneDescriptor(
                        color: st.color,
                        isAnimated: inLeft,
                        isLeak: st.isLeak,
                        isActive: st.isActiveLeft,
                        isExplicitFocus: st.isExplicitFocus,
                        isDimmed: st.isDimmed,
                        stageProgress: stageT
                    )
                }

            let rightDescriptors: [RouteLaneDescriptor] = states.isEmpty
                ? [RouteLaneDescriptor(color: palette.tunnel, isAnimated: isProxyOnline, isLeak: false, isActive: isProxyOnline, isExplicitFocus: false, isDimmed: false, stageProgress: 0)]
                : states.map { st in
                    let inRight = st.isFlowing && st.cycleProgress >= 0.56 && (st.isActiveRight || st.isLeak)
                    let stageT = inRight ? min(1.0, (st.cycleProgress - 0.58) / 0.42) : 0
                    return RouteLaneDescriptor(
                        color: st.color,
                        isAnimated: inRight,
                        isLeak: st.isLeak,
                        isActive: st.isActiveRight,
                        isExplicitFocus: st.isExplicitFocus,
                        isDimmed: st.isDimmed,
                        stageProgress: stageT
                    )
                }

            // Compute active proxy sweep signal during Stage 2 (u ∈ [0.38, 0.62])
            let passingStage2: (progress: Double, color: Color)? = {
                for st in states where st.isFlowing && st.cycleProgress >= 0.36 && st.cycleProgress <= 0.64 {
                    let p = (st.cycleProgress - 0.36) / 0.28
                    return (min(max(p, 0), 1), st.color)
                }
                return nil
            }()

            let focusedColor: Color? = {
                if let fid = focusedId, let st = states.first(where: { $0.id == fid }) {
                    return st.color
                }
                return nil
            }()

            HStack(spacing: compact ? 3 : 8) {
                // Column 1: App Nodes
                VStack(spacing: laneSpacing) {
                    if list.isEmpty {
                        emptyAppLane
                            .frame(height: laneHeight)
                    } else {
                        ForEach(Array(list.enumerated()), id: \.element.id) { idx, snap in
                            let accent = laneAccentColor(at: idx, for: snap)
                            let isExplicit = focusedId == snap.id
                            let isDimmed = focusedId != nil && focusedId != snap.id
                            appLaneNode(snap, accent: accent, isHighlighted: isExplicit)
                                .frame(height: laneHeight)
                                .opacity(isDimmed ? 0.24 : 1.0)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    toggleHighlight(for: snap.id)
                                }
                        }
                    }
                }
                .modifier(RouteColumnWidthModifier(compact: compact, compactWidth: 96, wideMin: 120, wideIdeal: 145, wideMax: 165, alignment: .leading))

                // Column 2: Hairline Converging Bezier Connectors
                ConvergingRouteCanvas(
                    lanes: leftDescriptors,
                    direction: .fanIn,
                    laneHeight: laneHeight,
                    laneSpacing: laneSpacing
                )
                .frame(height: totalHeight)
                .frame(minWidth: compact ? 24 : 36, maxWidth: .infinity)

                // Column 3: Animated Shared Proxy Client Node
                centerProxyNode(
                    now: now,
                    anyAnimated: anyLaneAnimated,
                    sweep: passingStage2,
                    focusedColor: focusedColor
                )
                .frame(width: compact ? 102 : 146)
                .frame(height: totalHeight, alignment: .center)

                // Column 4: Hairline Fan-Out Bezier Connectors
                ConvergingRouteCanvas(
                    lanes: rightDescriptors,
                    direction: .fanOut,
                    laneHeight: laneHeight,
                    laneSpacing: laneSpacing
                )
                .frame(height: totalHeight)
                .frame(minWidth: compact ? 24 : 36, maxWidth: .infinity)

                // Column 5: Per-App Exit Region & IP Nodes
                VStack(spacing: laneSpacing) {
                    if list.isEmpty {
                        exitLaneNode(
                            probe: fallbackProbe,
                            accent: palette.tunnel,
                            hasLeak: false,
                            hasWarn: false,
                            isHighlighted: false
                        )
                        .frame(height: laneHeight)
                    } else {
                        ForEach(Array(list.enumerated()), id: \.element.id) { idx, snap in
                            let probe = snap.appExitProbe ?? fallbackProbe
                            let hasLeak = snap.hasDirectLeak || snap.hasWebRTCLeak
                            let hasWarn = snap.geoViolationMessage != nil || snap.exitIPDriftMessage != nil
                                || (snap.config.id == "claude" && probe?.matchesExpected == false)
                            let accent = laneAccentColor(at: idx, for: snap)
                            let isExplicit = focusedId == snap.id
                            let isDimmed = focusedId != nil && focusedId != snap.id
                            exitLaneNode(
                                probe: probe,
                                accent: accent,
                                hasLeak: hasLeak,
                                hasWarn: hasWarn,
                                isHighlighted: isExplicit
                            )
                            .frame(height: laneHeight)
                            .opacity(isDimmed ? 0.24 : 1.0)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                toggleHighlight(for: snap.id)
                            }
                        }
                    }
                }
                .modifier(RouteColumnWidthModifier(compact: compact, compactWidth: 98, wideMin: 124, wideIdeal: 150, wideMax: 170, alignment: .trailing))
            }
        }
    }

    private var emptyAppLane: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: compact ? 14 : 18))
                .foregroundStyle(palette.tunnel)
            VStack(alignment: .leading, spacing: 1) {
                Text("AI 客户端")
                    .font(.system(size: compact ? 10.5 : 12, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Text("等待运行")
                    .font(.system(size: compact ? 8.5 : 9.5, design: .monospaced))
                    .foregroundStyle(palette.textMuted)
            }
            Spacer(minLength: 0)
        }
    }

    private func appLaneNode(_ snap: AppNetworkSnapshot, accent: Color, isHighlighted: Bool) -> some View {
        let hasLeak = snap.hasDirectLeak || snap.hasWebRTCLeak
        let subText: String = {
            if snap.isFrozen { return "已冻结" }
            if snap.hasWebRTCLeak { return "WebRTC泄漏" }
            if snap.hasDirectLeak { return "直连泄漏!" }
            if snap.isRunning {
                let portTag = snap.primaryRoute == .shadowrocketTUN
                    ? (tunnelHealth.shadowrocketInterface ?? "TUN")
                    : ":\(String(resolvedPort(for: snap)))"
                return compact ? "\(snap.connections.count)连 · \(portTag)" : "\(snap.connections.count) 连接 · \(portTag)"
            }
            return "未运行"
        }()

        return HStack(spacing: compact ? 5 : 7) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(accent)
                .frame(width: 2.5, height: compact ? 18 : 22)

            AppIconView(
                bundlePath: snap.config.bundlePath,
                fallbackSymbol: snap.config.iconSymbol,
                size: compact ? 19 : 24,
                appNameHint: snap.config.name
            )

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 3) {
                    Text(L10n.t(snap.config.name))
                        .font(.system(size: compact ? 10 : 11.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.80)
                    if snap.config.isPriority {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 7))
                            .foregroundStyle(palette.warning)
                    }
                }
                Text(L10n.t(subText))
                    .font(.system(size: compact ? 8.5 : 9.5, design: .monospaced))
                    .foregroundStyle(hasLeak ? palette.danger : palette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHighlighted ? accent.opacity(0.11) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(isHighlighted ? accent.opacity(0.45) : Color.clear, lineWidth: 0.7)
        )
    }

    private func centerProxyNode(
        now: TimeInterval,
        anyAnimated: Bool,
        sweep: (progress: Double, color: Color)?,
        focusedColor: Color?
    ) -> some View {
        let allBypassed = !displayedSnapshots.isEmpty && displayedSnapshots.allSatisfy { $0.hasDirectLeak || $0.hasWebRTCLeak }
        let activeTint = focusedColor ?? sweep?.color ?? palette.tunnel
        let shimmerAngle = Angle.degrees(anyAnimated ? (now * 95.0).truncatingRemainder(dividingBy: 360.0) : 0)
        let dotPulseOpacity = anyAnimated ? (0.45 + 0.55 * abs(sin(now * 2.8))) : 0.85

        let cardBg: Color = allBypassed
            ? palette.danger.opacity(0.08)
            : (isProxyOnline ? activeTint.opacity(sweep != nil ? 0.12 : 0.08) : palette.pillBg)

        let subLabel: String = {
            if allBypassed { return "被绕过" }
            if !tunnelHealth.proxyPortOpen { return "离线" }
            let portStr = String(tunnelHealth.detectedProxyPort)
            if let firstVPN = tunnelHealth.activeTunnels.first(where: { $0.label == "SR" || $0.label == "VPN" }) {
                return ":\(portStr) · \(firstVPN.interface)"
            }
            return ":\(portStr) · 就绪"
        }()

        return ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(cardBg)

            // Stage 2 left-to-right packet pass sweep across the proxy card
            if let sweep, isProxyOnline && !allBypassed {
                GeometryReader { geo in
                    let w = geo.size.width
                    let sweepWidth = max(24, w * 0.45)
                    let xOffset = -sweepWidth + (w + sweepWidth) * sweep.progress
                    LinearGradient(
                        colors: [.clear, sweep.color.opacity(0.32), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: sweepWidth)
                    .offset(x: xOffset)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack(spacing: compact ? 4.5 : 7) {
                AppIconView(
                    bundlePath: tunnelHealth.detectedProxyAppPath,
                    fallbackSymbol: "network",
                    size: compact ? 18 : 22,
                    appNameHint: tunnelHealth.detectedProxyAppName
                )

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(L10n.t(tunnelHealth.detectedProxyAppName ?? "本地代理"))
                        .font(.system(size: compact ? 9.5 : 11, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    HStack(spacing: 3) {
                        if isProxyOnline && !allBypassed {
                            Circle()
                                .fill(palette.safe)
                                .frame(width: 4.5, height: 4.5)
                                .opacity(dotPulseOpacity)
                        }
                        Text(L10n.t(subLabel))
                            .font(.system(size: compact ? 8 : 9, design: .monospaced))
                            .foregroundStyle(allBypassed ? palette.danger : (isProxyOnline ? palette.safe : palette.warning))
                            .lineLimit(1)
                            .minimumScaleFactor(0.76)
                    }
                }
            }
            .padding(.horizontal, compact ? 5.5 : 10)
            .padding(.vertical, compact ? 5 : 6)
        }
        .frame(height: compact ? 38 : 46)
        .overlay {
            if allBypassed {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(palette.danger.opacity(0.45), style: StrokeStyle(lineWidth: 0.9, dash: [3, 2.5]))
            } else if anyAnimated && isProxyOnline {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        AngularGradient(
                            gradient: Gradient(colors: [
                                activeTint.opacity(0.18),
                                activeTint.opacity(sweep != nil ? 0.85 : 0.60),
                                palette.safe.opacity(0.45),
                                activeTint.opacity(0.18)
                            ]),
                            center: .center,
                            angle: shimmerAngle
                        ),
                        lineWidth: focusedColor != nil ? 1.1 : 0.85
                    )
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isProxyOnline ? activeTint.opacity(0.28) : palette.cardStrokeTop, lineWidth: 0.7)
            }
        }
        .opacity(allBypassed ? 0.6 : 1.0)
    }

    private func exitLaneNode(
        probe: ExitProbeResult?,
        accent: Color,
        hasLeak: Bool,
        hasWarn: Bool,
        isHighlighted: Bool
    ) -> some View {
        let title: String = {
            if let p = probe, (p.ip != nil || p.country != nil) {
                return "\(p.country ?? "?")/\(p.colo ?? "-")"
            }
            if isProbing { return "探测中..." }
            if !isProxyOnline { return "代理离线" }
            return "待探测"
        }()
        let subtitle: String = {
            if let ip = probe?.ip, !ip.isEmpty { return ip }
            if let country = probe?.country, !country.isEmpty {
                if let ms = probe?.latencyMs {
                    return "\(ms)ms · 域名分流"
                }
                return "域名分流生效"
            }
            return probe?.error ?? "-"
        }()
        let isBad = hasLeak || hasWarn

        return HStack(spacing: compact ? 4.5 : 6.5) {
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 1.5) {
                Text(L10n.t(title))
                    .font(.system(size: compact ? 10 : 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isBad ? palette.danger : palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                Text(L10n.t(subtitle))
                    .font(.system(size: compact ? 8 : 9.5, design: .monospaced))
                    .foregroundStyle(isBad ? palette.danger : (isHighlighted ? accent : palette.textSecondary))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            Text(L10n.t(CountryFlag.emoji(for: probe?.country)))
                .font(.system(size: compact ? 14.5 : 19))
                .frame(width: compact ? 17 : 23)

            RoundedRectangle(cornerRadius: 1.5)
                .fill(isBad ? palette.danger : accent)
                .frame(width: 2.5, height: compact ? 18 : 22)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHighlighted ? accent.opacity(0.11) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(isHighlighted ? accent.opacity(0.45) : Color.clear, lineWidth: 0.7)
        )
    }
}

private struct RouteColumnWidthModifier: ViewModifier {
    let compact: Bool
    let compactWidth: CGFloat
    let wideMin: CGFloat
    let wideIdeal: CGFloat
    let wideMax: CGFloat
    let alignment: Alignment

    func body(content: Content) -> some View {
        if compact {
            content.frame(width: compactWidth, alignment: alignment)
        } else {
            content.frame(minWidth: wideMin, idealWidth: wideIdeal, maxWidth: wideMax, alignment: alignment)
        }
    }
}

private struct RouteLaneRuntime {
    let id: String
    let color: Color
    let isActiveLeft: Bool
    let isActiveRight: Bool
    let isLeak: Bool
    let isFlowing: Bool
    let isExplicitFocus: Bool
    let isDimmed: Bool
    let cycleProgress: Double
}

private struct RouteLaneDescriptor: Equatable {
    let color: Color
    let isAnimated: Bool
    let isLeak: Bool
    let isActive: Bool
    let isExplicitFocus: Bool
    let isDimmed: Bool
    let stageProgress: Double
}

private enum RouteFlowDirection {
    case fanIn
    case fanOut
}

private struct ConvergingRouteCanvas: View {
    @Environment(\.appPalette) private var palette
    let lanes: [RouteLaneDescriptor]
    let direction: RouteFlowDirection
    let laneHeight: CGFloat
    let laneSpacing: CGFloat

    var body: some View {
        Canvas { graphics, size in
            let count = lanes.count
            guard count > 0, size.width > 8 else { return }

            let midY = size.height / 2
            let spread = count > 1 ? min(9.0, CGFloat(count - 1) * 4.2) : 0

            // Draw dimmed lanes first so highlighted/active curves always layer cleanly on top.
            let drawOrder = (0..<count).sorted { a, b in
                if lanes[a].isDimmed != lanes[b].isDimmed {
                    return lanes[a].isDimmed && !lanes[b].isDimmed
                }
                return !lanes[a].isExplicitFocus && lanes[b].isExplicitFocus
            }

            for i in drawOrder {
                let lane = lanes[i]
                let outerY = CGFloat(i) * (laneHeight + laneSpacing) + laneHeight / 2
                let innerY: CGFloat = count == 1
                    ? midY
                    : midY + (CGFloat(i) / CGFloat(count - 1) - 0.5) * 2.0 * spread

                let p0: CGPoint
                let p3: CGPoint
                if direction == .fanIn {
                    p0 = CGPoint(x: 1, y: outerY)
                    p3 = CGPoint(x: size.width - 4, y: innerY)
                } else {
                    p0 = CGPoint(x: 1, y: innerY)
                    p3 = CGPoint(x: size.width - 4, y: outerY)
                }

                let dx = p3.x - p0.x
                let c1 = CGPoint(x: p0.x + dx * 0.48, y: p0.y)
                let c2 = CGPoint(x: p3.x - dx * 0.48, y: p3.y)

                var curve = Path()
                curve.move(to: p0)
                curve.addCurve(to: p3, control1: c1, control2: c2)

                let dimFactor: Double = lane.isDimmed ? 0.22 : 1.0
                let lineColor: Color = lane.isLeak
                    ? palette.danger
                    : (lane.isActive ? lane.color : palette.textMuted.opacity(0.45))

                let baseWidth: CGFloat = lane.isExplicitFocus ? 1.25 : 0.9

                if lane.isLeak {
                    graphics.stroke(
                        curve,
                        with: .color(lineColor.opacity(0.88 * dimFactor)),
                        style: StrokeStyle(lineWidth: baseWidth, lineCap: .round, dash: [3, 2.5])
                    )
                } else if lane.isActive {
                    graphics.stroke(
                        curve,
                        with: .color(lineColor.opacity((lane.isExplicitFocus ? 0.90 : 0.55) * dimFactor)),
                        style: StrokeStyle(lineWidth: baseWidth, lineCap: .round)
                    )
                } else {
                    graphics.stroke(
                        curve,
                        with: .color(lineColor.opacity(0.35 * dimFactor)),
                        style: StrokeStyle(lineWidth: 0.85, lineCap: .round, dash: [2, 2.5])
                    )
                }

                // Delicate mini chevron
                var arrow = Path()
                arrow.move(to: CGPoint(x: p3.x - 3.3, y: p3.y - 2.4))
                arrow.addLine(to: CGPoint(x: p3.x + 1.0, y: p3.y))
                arrow.addLine(to: CGPoint(x: p3.x - 3.3, y: p3.y + 2.4))
                graphics.stroke(
                    arrow,
                    with: .color(lineColor.opacity((lane.isActive || lane.isLeak ? 0.85 : 0.4) * dimFactor)),
                    style: StrokeStyle(lineWidth: lane.isExplicitFocus ? 1.15 : 0.95, lineCap: .round, lineJoin: .round)
                )

                // Synchronized Stage 1 or Stage 3 slender light-streak comet
                if !lane.isDimmed && lane.isAnimated {
                    let head = lane.stageProgress
                    let streakLen = 0.26
                    let steps = 9
                    let streakColor = lane.isLeak ? palette.danger : lane.color
                    let streakWidth: CGFloat = lane.isExplicitFocus ? 1.85 : 1.45

                    for s in 0..<steps {
                        let f0 = CGFloat(s) / CGFloat(steps)
                        let f1 = CGFloat(s + 1) / CGFloat(steps)
                        let t0 = max(0, CGFloat(head - streakLen) + CGFloat(streakLen) * f0)
                        let t1 = min(1.0, max(0, CGFloat(head - streakLen) + CGFloat(streakLen) * f1))
                        guard t1 > t0 else { continue }

                        var seg = Path()
                        seg.move(to: evalCubic(t0, p0: p0, c1: c1, c2: c2, p3: p3))
                        seg.addLine(to: evalCubic(t1, p0: p0, c1: c1, c2: c2, p3: p3))
                        graphics.stroke(
                            seg,
                            with: .color(streakColor.opacity(0.12 + 0.85 * Double(f1))),
                            style: StrokeStyle(lineWidth: streakWidth, lineCap: .round)
                        )
                    }
                }
            }
        }
    }

    private func evalCubic(_ t: CGFloat, p0: CGPoint, c1: CGPoint, c2: CGPoint, p3: CGPoint) -> CGPoint {
        let mt = 1 - t
        let mt2 = mt * mt
        let t2 = t * t
        let a = mt2 * mt
        let b = 3 * mt2 * t
        let c = 3 * mt * t2
        let d = t2 * t
        return CGPoint(
            x: a * p0.x + b * c1.x + c * c2.x + d * p3.x,
            y: a * p0.y + b * c1.y + c * c2.y + d * p3.y
        )
    }
}
