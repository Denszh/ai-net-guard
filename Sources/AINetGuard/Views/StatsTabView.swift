import Charts
import SwiftUI

enum StatsRange: String, CaseIterable, Identifiable {
    case today = "今日"
    case sevenDays = "近 7 天"

    var id: String { rawValue }
}

struct StatsTabView: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.appPalette) private var palette
    @State private var range: StatsRange = .today

    private var sevenDaySeries: [DailyStatsRecord] {
        StatsStore.dailySeries(from: engine.dailyStats, days: 7)
    }

    private var activeRecords: [DailyStatsRecord] {
        if range == .today {
            let todayKey = StatsStore.dateKey()
            return [engine.dailyStats[todayKey] ?? DailyStatsRecord(dateKey: todayKey)]
        }
        return sevenDaySeries
    }

    private var summary: (
        totalIn: UInt64,
        totalOut: UInt64,
        safetyPct: Double,
        leakEvents: Int,
        avgLatencyMs: Int?,
        sessionCount: Int
    ) {
        var totalIn: UInt64 = 0
        var totalOut: UInt64 = 0
        var safeSamples = 0
        var leakSamples = 0
        var leakEvents = 0
        var latSum = 0
        var latCount = 0
        var sessions = Set<String>()

        for rec in activeRecords {
            totalIn &+= rec.totalBytesIn
            totalOut &+= rec.totalBytesOut
            safeSamples += rec.safeSamples
            leakSamples += rec.leakSamples
            leakEvents += rec.leakEvents
            latSum += rec.latencySumMs
            latCount += rec.latencyCount
            sessions.formUnion(rec.sessionIds)
        }

        let totalSamples = safeSamples + leakSamples
        let safetyPct = totalSamples > 0 ? Double(safeSamples) / Double(totalSamples) * 100.0 : 100.0
        let avgLat = latCount > 0 ? (latSum / latCount) : (engine.claudeProbe?.latencyMs ?? engine.generalProbe?.latencyMs)
        return (totalIn, totalOut, safetyPct, leakEvents, avgLat, max(sessions.count, engine.sessions.count))
    }

    private var appLeaderboard: [(id: String, name: String, bundlePath: String?, iconSymbol: String, bytes: UInt64)] {
        var totals: [String: UInt64] = [:]
        var names: [String: String] = [:]
        for rec in activeRecords {
            for (appId, bytes) in rec.bytesByApp {
                totals[appId, default: 0] &+= bytes
            }
            for (appId, name) in rec.appNames {
                names[appId] = name
            }
        }

        let sumTotals = totals.values.reduce(0, +)
        if sumTotals == 0 {
            for snap in engine.snapshots {
                let b = snap.totalBytesIn + snap.totalBytesOut
                if b > 0 {
                    totals[snap.id] = b
                    names[snap.id] = snap.config.name
                }
            }
        }

        let cfgById = Dictionary(uniqueKeysWithValues: engine.settings.monitoredApps.map { ($0.id, $0) })
        return totals
            .filter { $0.value > 0 }
            .map { appId, bytes in
                let cfg = cfgById[appId]
                return (
                    id: appId,
                    name: cfg?.name ?? names[appId] ?? appId,
                    bundlePath: cfg?.bundlePath,
                    iconSymbol: cfg?.iconSymbol ?? "app.badge.checkmark",
                    bytes: bytes
                )
            }
            .sorted { $0.bytes > $1.bytes }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Picker("", selection: $range) {
                    ForEach(StatsRange.allCases) { r in
                        Text(r.rawValue).tag(r)
                    }
                }
                .pickerStyle(.segmented)

                kpiGrid
                aiSessionTokenCard
                sevenDayBarChart
                topAppsCard
            }
            .padding(11)
        }
    }

    private var kpiGrid: some View {
        let s = summary
        let totalBytes = s.totalIn &+ s.totalOut
        let displayTotal = totalBytes > 0 ? totalBytes : engine.totalSessionBytes
        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            kpiCard(
                title: "监控流量",
                value: ByteFormatter.total(displayTotal),
                subtitle: "↓ \(ByteFormatter.total(s.totalIn)) · ↑ \(ByteFormatter.total(s.totalOut))",
                color: palette.tunnel
            )
            kpiCard(
                title: "安全合规率",
                value: String(format: "%.1f%%", s.safetyPct),
                subtitle: s.leakEvents == 0 ? "0 次直连泄漏" : "\(s.leakEvents) 次泄漏",
                color: s.leakEvents == 0 ? palette.safe : palette.danger
            )
            kpiCard(
                title: "平均延迟",
                value: s.avgLatencyMs.map { "\($0) ms" } ?? "-",
                subtitle: engine.claudeProbe?.country.map { "\($0) / \(engine.claudeProbe?.colo ?? "-")" } ?? "待探测",
                color: palette.safe
            )
            kpiCard(
                title: "目标会话",
                value: "\(s.sessionCount)",
                subtitle: "活跃 \(engine.snapshots.reduce(0) { $0 + $1.connections.count }) 条",
                color: palette.intranet
            )
        }
    }

    private func kpiCard(title: String, value: String, subtitle: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(palette.textSecondary)
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
            Text(subtitle)
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .liquidGlassCard(cornerRadius: 11)
    }

    private var aiSessionTokenCard: some View {
        let ai = engine.aiSessionSummary
        let turns = range == .today ? ai.todayTurns : ai.weekTurns
        let sessCount = range == .today ? ai.todaySessions : ai.weekSessions
        let totalTok = range == .today ? ai.todayTotalTokens : ai.weekTotalTokens

        return HStack(spacing: 10) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 14))
                .foregroundStyle(palette.intranet)

            if ai.scannedFiles == 0 {
                Text("未检测到本地 AI 会话日志")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("AI 会话关联 · \(turns) 轮 / \(sessCount) 会话")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("\(ByteFormatter.tokens(totalTok)) Tokens\(ai.lastActiveModel.map { " · \($0)" } ?? "")")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer()
        }
        .padding(10)
        .liquidGlassCard(accent: palette.intranet.opacity(0.45), cornerRadius: 11)
    }

    private var sevenDayBarChart: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("近 7 天流量")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.textSecondary)

            Chart(sevenDaySeries) { rec in
                let shortDate = String(rec.dateKey.dropFirst(5)).replacingOccurrences(of: "-", with: "/")
                BarMark(
                    x: .value("日期", shortDate),
                    y: .value("流量", Double(rec.totalBytes))
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [palette.tunnel, palette.safe],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .cornerRadius(4)
            }
            .chartXAxis {
                AxisMarks { _ in
                    AxisValueLabel()
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(palette.textSecondary)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                        .foregroundStyle(palette.textMuted.opacity(0.35))
                    AxisValueLabel {
                        if let bytes = value.as(Double.self) {
                            Text(ByteFormatter.total(UInt64(max(0, bytes))))
                                .font(.system(size: 8.5, design: .monospaced))
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                }
            }
            .frame(height: 96)
        }
        .padding(10)
        .liquidGlassCard(cornerRadius: 11)
    }

    private var topAppsCard: some View {
        let items = appLeaderboard
        let totalBytes = max(UInt64(1), items.reduce(0) { $0 + $1.bytes })

        return VStack(alignment: .leading, spacing: 8) {
            Text("应用流量排行")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.textSecondary)

            if items.isEmpty {
                Text("等待采样累计...")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary)
            } else {
                ForEach(items, id: \.id) { item in
                    let pct = Double(item.bytes) / Double(totalBytes)
                    HStack(spacing: 8) {
                        AppIconView(bundlePath: item.bundlePath, fallbackSymbol: item.iconSymbol, size: 18)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(item.name)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.textPrimary)
                                Spacer()
                                Text("\(ByteFormatter.total(item.bytes)) (\(Int((pct * 100).rounded()))%)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(palette.textSecondary)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(palette.pillBg)
                                        .frame(height: 4)
                                    Capsule()
                                        .fill(
                                            LinearGradient(
                                                colors: [palette.tunnel, palette.safe],
                                                startPoint: .leading,
                                                endPoint: .trailing
                                            )
                                        )
                                        .frame(width: max(6, geo.size.width * pct), height: 4)
                                }
                            }
                            .frame(height: 4)
                        }
                    }
                }
            }
        }
        .padding(10)
        .liquidGlassCard(cornerRadius: 11)
    }
}
