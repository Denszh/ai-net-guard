import SwiftUI

enum ConnectionsSubTab: String, CaseIterable, Identifiable {
    case live = "实时连接"
    case sessions = "会话历史"

    var id: String { rawValue }
}

struct ConnectionsTabView: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.appPalette) private var palette
    @Binding var selectedAppId: String?
    @Binding var onlyAnomalies: Bool
    @State private var subTab: ConnectionsSubTab = .live
    @State private var includeLocalIPC: Bool = false

    private var filteredConnections: [(appName: String, record: ConnectionRecord)] {
        var result: [(String, ConnectionRecord)] = []
        for snap in engine.snapshots {
            if let filterId = selectedAppId, snap.id != filterId { continue }
            let list = includeLocalIPC ? (snap.connections + snap.localIPCConnections) : snap.connections
            for conn in list {
                if onlyAnomalies {
                    let isAbnormal = (conn.routeKind == .directLeak)
                        || (snap.config.requireExplicitProxy && conn.routeKind == .shadowrocketTUN)
                    if !isAbnormal { continue }
                }
                result.append((snap.config.name, conn))
            }
        }
        return result.sorted { $0.1.routeKind.priorityRank > $1.1.routeKind.priorityRank }
    }

    private var filteredSessions: [NetworkSessionRecord] {
        engine.sessions.filter { sess in
            if let filterId = selectedAppId, sess.appId != filterId { return false }
            if onlyAnomalies && sess.routeKind != .directLeak { return false }
            return true
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            Picker("", selection: $subTab) {
                ForEach(ConnectionsSubTab.allCases) { item in
                    Text(L10n.t(item.rawValue)).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)

            filterHeader
            Divider().opacity(0.20)

            ZStack {
                if subTab == .live {
                    liveConnectionsBody
                        .transition(.opacity)
                } else {
                    sessionsBody
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .animation(AppMotion.tabFade, value: subTab)
        }
        .padding(.top, 8)
    }

    private var filterHeader: some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    filterChip(title: "全部", isSelected: selectedAppId == nil) {
                        selectedAppId = nil
                    }
                    ForEach(engine.snapshots) { snap in
                        filterChip(
                            title: "\(snap.config.name) (\(snap.connections.count))",
                            isSelected: selectedAppId == snap.id
                        ) {
                            selectedAppId = (selectedAppId == snap.id) ? nil : snap.id
                        }
                    }
                }
                .padding(.horizontal, 12)
            }

            HStack(spacing: 12) {
                Toggle("仅异常", isOn: $onlyAnomalies)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textPrimary)
                if subTab == .live {
                    Toggle("含本地 IPC", isOn: $includeLocalIPC)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textPrimary)
                }
                Spacer()
                Text(L10n.t(subTab == .live ? "\(filteredConnections.count) 条" : "\(filteredSessions.count) 会话"))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.textSecondary)
            }
            .padding(.horizontal, 12)
        }
    }

    @ViewBuilder
    private var liveConnectionsBody: some View {
        let explicitCount = filteredConnections.filter { $0.record.routeKind == .proxyLock }.count
        let tunCount = filteredConnections.filter { $0.record.routeKind == .shadowrocketTUN }.count
        let leakCount = filteredConnections.filter { $0.record.routeKind == .directLeak }.count

        if filteredConnections.isEmpty {
            emptyState(
                icon: onlyAnomalies ? "checkmark.shield" : "network",
                title: onlyAnomalies ? "无异常连接" : "无活跃连接"
            )
        } else {
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    Label("显式代理 \(explicitCount)", systemImage: "lock.shield")
                        .foregroundStyle(explicitCount > 0 ? palette.safe : palette.textMuted)
                    Label("TUN 隧道 \(tunCount)", systemImage: "network")
                        .foregroundStyle(tunCount > 0 ? palette.tunnel : palette.textMuted)
                    if leakCount > 0 {
                        Label("直连 \(leakCount)", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(palette.danger)
                    }
                    Spacer()
                }
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .padding(.horizontal, 12)

                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(filteredConnections, id: \.record.id) { item in
                            connectionRow(appName: item.appName, record: item.record)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
            }
        }
    }

    @ViewBuilder
    private var sessionsBody: some View {
        let total = filteredSessions.count
        let leakCount = filteredSessions.filter { $0.routeKind == .directLeak }.count
        let safeRatio = total == 0 ? 100 : Int((Double(total - leakCount) / Double(total) * 100.0).rounded())

        VStack(spacing: 8) {
            HStack(spacing: 6) {
                kpiBox(title: "会话", value: "\(total)", color: palette.tunnel)
                kpiBox(title: "活跃", value: "\(filteredSessions.filter(\.isActive).count)", color: palette.safe)
                kpiBox(title: "安全率", value: "\(safeRatio)%", color: leakCount == 0 ? palette.safe : palette.danger)
            }
            .padding(.horizontal, 12)

            routeDistributionBar
                .padding(.horizontal, 12)

            if filteredSessions.isEmpty {
                emptyState(icon: "clock.arrow.circlepath", title: "暂无会话记录")
            } else {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(filteredSessions) { sess in
                            sessionRow(sess)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
            }
        }
    }

    private var routeDistributionBar: some View {
        let counts = Dictionary(grouping: filteredSessions, by: { $0.routeKind }).mapValues { $0.count }
        let total = max(1, filteredSessions.count)
        let orderedKinds: [RouteKind] = [.proxyLock, .shadowrocketTUN, .aTrust, .tailscale, .directLeak]
        let nonZero = orderedKinds.filter { (counts[$0] ?? 0) > 0 }

        return Group {
            if !nonZero.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    GeometryReader { geo in
                        HStack(spacing: 2) {
                            ForEach(nonZero, id: \.self) { kind in
                                let c = counts[kind] ?? 0
                                let w = max(6, geo.size.width * CGFloat(c) / CGFloat(total))
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(palette.color(for: kind))
                                    .frame(width: w, height: 6)
                            }
                        }
                    }
                    .frame(height: 6)

                    HStack(spacing: 8) {
                        ForEach(nonZero, id: \.self) { kind in
                            HStack(spacing: 3) {
                                Circle().fill(palette.color(for: kind)).frame(width: 5, height: 5)
                                Text("\(kind.shortLabel) \(counts[kind] ?? 0)")
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                    }
                }
                .padding(8)
                .liquidGlassCard(cornerRadius: 9)
            }
        }
    }

    private func kpiBox(title: String, value: String, color: Color) -> some View {
        VStack(spacing: 1) {
            Text(L10n.t(value))
                .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
            Text(L10n.t(title))
                .font(.system(size: 9.5))
                .foregroundStyle(palette.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .liquidGlassCard(cornerRadius: 9)
    }

    private func sessionRow(_ sess: NetworkSessionRecord) -> some View {
        let dur = ByteFormatter.duration(sess.lastSeen.timeIntervalSince(sess.firstSeen))
        let rColor = palette.color(for: sess.routeKind)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(sess.isActive ? palette.safe : palette.textMuted.opacity(0.5))
                    .frame(width: 6, height: 6)
                Text(L10n.t(sess.appName))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Text(L10n.t(sess.processName))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.textSecondary)
                Spacer()
                StatusBadge(text: sess.routeKind.shortLabel, color: rColor)
            }
            HStack {
                Text("\(sess.proto) \(sess.remoteEndpoint)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Spacer()
                Text("\(dur) · \(sess.hitCount)次")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(palette.textSecondary)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .liquidGlassCard(
            accent: sess.routeKind == .directLeak ? palette.danger : nil,
            tint: sess.routeKind == .directLeak ? palette.danger.opacity(0.10) : nil,
            cornerRadius: 9
        )
    }

    private func emptyState(icon: String, title: String) -> some View {
        VStack(spacing: 6) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 24))
                .foregroundStyle(palette.textSecondary)
            Text(L10n.t(title))
                .font(.system(size: 12))
                .foregroundStyle(palette.textSecondary)
            Spacer()
        }
    }

    private func filterChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(L10n.t(title))
                .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(isSelected ? palette.tunnel.opacity(0.24) : palette.pillBg)
                .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func connectionRow(appName: String, record: ConnectionRecord) -> some View {
        let rColor = palette.color(for: record.routeKind)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(L10n.t(appName))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Text("\(record.processName)(\(record.pid))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.textSecondary)
                Spacer()
                StatusBadge(text: record.routeKind.shortLabel, color: rColor)
            }
            HStack(spacing: 4) {
                Text(L10n.t(record.proto))
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.textSecondary)
                Text("\(record.localEndpoint) → \(record.remoteEndpoint)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Spacer()
                Text(L10n.t(record.state))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(palette.textMuted)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .liquidGlassCard(
            accent: record.routeKind == .directLeak ? palette.danger : nil,
            tint: record.routeKind == .directLeak ? palette.danger.opacity(0.10) : nil,
            cornerRadius: 9
        )
    }
}
