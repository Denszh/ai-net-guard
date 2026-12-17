import Charts
import SwiftUI

enum StatsRange: String, CaseIterable, Identifiable {
    case today = "今日"
    case sevenDays = "近 7 天"
    case thirtyDays = "近 30 天"
    case custom = "自定义"

    var id: String { rawValue }
}

private enum CustomRangePreset: String, CaseIterable, Identifiable {
    case yesterday = "昨日"
    case fourteenDays = "近 14 天"
    case thisMonth = "本月"
    case ninetyDays = "近 90 天"

    var id: String { rawValue }
}

struct StatsTabView: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.appPalette) private var palette
    @State private var range: StatsRange = .today
    @State private var customStartDate: Date = Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: Date())) ?? Date()
    @State private var customEndDate: Date = Calendar.current.startOfDay(for: Date())

    private var todayStart: Date {
        Calendar.current.startOfDay(for: Date())
    }

    private var minSelectableDate: Date {
        Calendar.current.date(byAdding: .day, value: -89, to: todayStart) ?? todayStart
    }

    private var resolvedDateBounds: (start: Date, end: Date) {
        let cal = Calendar.current
        let today = todayStart
        switch range {
        case .today:
            return (today, today)
        case .sevenDays:
            let start = cal.date(byAdding: .day, value: -6, to: today) ?? today
            return (start, today)
        case .thirtyDays:
            let start = cal.date(byAdding: .day, value: -29, to: today) ?? today
            return (start, today)
        case .custom:
            let s = min(cal.startOfDay(for: customStartDate), today)
            let e = min(cal.startOfDay(for: customEndDate), today)
            return (min(s, e), max(s, e))
        }
    }

    private var activeRecords: [DailyStatsRecord] {
        let bounds = resolvedDateBounds
        return StatsStore.dateRangeSeries(
            from: engine.dailyStats,
            startDate: bounds.start,
            endDate: bounds.end
        )
    }

    private var chartSeries: [DailyStatsRecord] {
        if range == .today {
            return StatsStore.dailySeries(from: engine.dailyStats, days: 7)
        }
        return activeRecords
    }

    private var todayKey: String {
        StatsStore.dateKey()
    }

    private var includesToday: Bool {
        activeRecords.contains(where: { $0.dateKey == todayKey })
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
        let avgLat: Int? = latCount > 0
            ? (latSum / latCount)
            : (includesToday ? (engine.claudeProbe?.latencyMs ?? engine.generalProbe?.latencyMs) : nil)
        let sessCount = includesToday ? max(sessions.count, engine.sessions.count) : sessions.count
        return (totalIn, totalOut, safetyPct, leakEvents, avgLat, sessCount)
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
        if sumTotals == 0 && includesToday {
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
                        Text(L10n.t(r.rawValue)).tag(r)
                    }
                }
                .pickerStyle(.segmented)

                if range == .custom {
                    customRangeCard
                        .transition(.opacity)
                }

                VStack(spacing: 10) {
                    kpiGrid
                    aiSessionTokenCard
                    trafficBarChart
                    topAppsCard
                }
                .animation(AppMotion.tabFade, value: range)
                .animation(AppMotion.tabFade, value: customStartDate)
                .animation(AppMotion.tabFade, value: customEndDate)
            }
            .padding(11)
        }
        .animation(AppMotion.tabFade, value: range)
    }

    private var customRangeCard: some View {
        let dayCount = activeRecords.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                DatePicker(
                    "开始",
                    selection: $customStartDate,
                    in: minSelectableDate...todayStart,
                    displayedComponents: .date
                )
                .labelsHidden()
                .datePickerStyle(.compact)
                .controlSize(.small)
                .onChange(of: customStartDate) { _, newVal in
                    let norm = Calendar.current.startOfDay(for: newVal)
                    if norm > customEndDate {
                        customEndDate = norm
                    }
                }

                Text("至")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary)

                DatePicker(
                    "结束",
                    selection: $customEndDate,
                    in: minSelectableDate...todayStart,
                    displayedComponents: .date
                )
                .labelsHidden()
                .datePickerStyle(.compact)
                .controlSize(.small)
                .onChange(of: customEndDate) { _, newVal in
                    let norm = Calendar.current.startOfDay(for: newVal)
                    if norm < customStartDate {
                        customStartDate = norm
                    }
                }

                Spacer()

                Text("共 \(dayCount) 天")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.tunnel)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .liquidGlassPill(tint: palette.tunnel.opacity(0.14))
            }

            HStack(spacing: 6) {
                ForEach(CustomRangePreset.allCases) { preset in
                    let active = isPresetActive(preset)
                    Button {
                        applyPreset(preset)
                    } label: {
                        Text(L10n.t(preset.rawValue))
                            .font(.system(size: 10, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? palette.tunnel : palette.textSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .liquidGlassPill(tint: active ? palette.tunnel.opacity(0.18) : nil)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
        }
        .padding(10)
        .liquidGlassCard(cornerRadius: 11)
    }

    private func presetBounds(for preset: CustomRangePreset) -> (Date, Date) {
        let cal = Calendar.current
        let today = todayStart
        switch preset {
        case .yesterday:
            let y = cal.date(byAdding: .day, value: -1, to: today) ?? today
            return (y, y)
        case .fourteenDays:
            let s = cal.date(byAdding: .day, value: -13, to: today) ?? today
            return (s, today)
        case .thisMonth:
            let comps = cal.dateComponents([.year, .month], from: today)
            let s = cal.date(from: comps) ?? today
            return (max(s, minSelectableDate), today)
        case .ninetyDays:
            return (minSelectableDate, today)
        }
    }

    private func isPresetActive(_ preset: CustomRangePreset) -> Bool {
        let cal = Calendar.current
        let (s, e) = presetBounds(for: preset)
        return cal.isDate(customStartDate, inSameDayAs: s) && cal.isDate(customEndDate, inSameDayAs: e)
    }

    private func applyPreset(_ preset: CustomRangePreset) {
        let (s, e) = presetBounds(for: preset)
        customStartDate = s
        customEndDate = e
    }

    private var kpiGrid: some View {
        let s = summary
        let totalBytes = s.totalIn &+ s.totalOut
        let displayTotal = (totalBytes == 0 && includesToday) ? engine.totalSessionBytes : totalBytes
        let latencySub: String = {
            if includesToday {
                return engine.claudeProbe?.country.map { "\($0) / \(engine.claudeProbe?.colo ?? "-")" } ?? "待探测"
            }
            return s.avgLatencyMs != nil ? "历史均值" : "所选范围无探测记录"
        }()
        let sessionSub = includesToday
            ? "活跃 \(engine.snapshots.reduce(0) { $0 + $1.connections.count }) 条"
            : "共 \(activeRecords.count) 天"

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
                subtitle: latencySub,
                color: palette.safe
            )
            kpiCard(
                title: "目标会话",
                value: "\(s.sessionCount)",
                subtitle: sessionSub,
                color: palette.intranet
            )
        }
    }

    private func kpiCard(title: String, value: String, subtitle: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L10n.t(title))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(palette.textSecondary)
            Text(L10n.t(value))
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
            Text(L10n.t(subtitle))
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
        let stats: (turns: Int, sessions: Int, totalTokens: Int) = {
            if !ai.dailyBuckets.isEmpty {
                return ai.aggregate(forDateKeys: activeRecords.map(\.dateKey))
            }
            switch range {
            case .today:
                return (ai.todayTurns, ai.todaySessions, ai.todayTotalTokens)
            case .sevenDays:
                return (ai.weekTurns, ai.weekSessions, ai.weekTotalTokens)
            case .thirtyDays, .custom:
                return ai.aggregate(forDateKeys: activeRecords.map(\.dateKey))
            }
        }()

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
                    Text("AI 会话关联 · \(stats.turns) 轮 / \(stats.sessions) 会话")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("\(ByteFormatter.tokens(stats.totalTokens)) Tokens\(ai.lastActiveModel.map { " · \($0)" } ?? "")")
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

    private static func shortDateLabel(_ dateKey: String) -> String {
        String(dateKey.dropFirst(5)).replacingOccurrences(of: "-", with: "/")
    }

    private func sparseXAxisLabels(for records: [DailyStatsRecord]) -> [String] {
        let labels = records.map { Self.shortDateLabel($0.dateKey) }
        guard labels.count > 8 else { return labels }
        let stride = max(1, Int(ceil(Double(labels.count - 1) / 5.0)))
        var picked: [String] = []
        for idx in labels.indices where idx % stride == 0 || idx == labels.count - 1 {
            if picked.last != labels[idx] {
                picked.append(labels[idx])
            }
        }
        return picked
    }

    private var chartHeaderTitle: String {
        let series = chartSeries
        guard let first = series.first, let last = series.last else { return "流量趋势" }
        let firstLabel = Self.shortDateLabel(first.dateKey)
        let lastLabel = Self.shortDateLabel(last.dateKey)
        switch range {
        case .today:
            return "近 7 天流量趋势（今日高亮）"
        case .sevenDays:
            return "近 7 天流量 · \(firstLabel) – \(lastLabel)"
        case .thirtyDays:
            return "近 30 天流量 · \(firstLabel) – \(lastLabel)"
        case .custom:
            if series.count == 1 {
                return "自定义流量 · \(firstLabel)"
            }
            return "自定义流量 · \(firstLabel) – \(lastLabel) (\(series.count)天)"
        }
    }

    private var trafficBarChart: some View {
        let series = chartSeries
        let xLabels = sparseXAxisLabels(for: series)
        let seriesTotalBytes = series.reduce(UInt64(0)) { $0 &+ $1.totalBytes }

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L10n.t(chartHeaderTitle))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                Spacer()
                Text("合计 \(ByteFormatter.total(seriesTotalBytes))")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(palette.textMuted)
            }

            Chart(series) { rec in
                let shortDate = Self.shortDateLabel(rec.dateKey)
                let barOpacity: Double = (range == .today && rec.dateKey != todayKey) ? 0.36 : 1.0
                BarMark(
                    x: .value("日期", shortDate),
                    y: .value("流量", Double(rec.totalBytes))
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [palette.tunnel.opacity(barOpacity), palette.safe.opacity(barOpacity)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .cornerRadius(series.count > 16 ? 2 : 4)
            }
            .chartXAxis {
                AxisMarks(values: xLabels) { _ in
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
                            Text(L10n.t(ByteFormatter.total(UInt64(max(0, bytes)))))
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
                Text(L10n.t(includesToday ? "等待采样累计..." : "所选时间范围内暂无采样数据"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary)
            } else {
                ForEach(items, id: \.id) { item in
                    let pct = Double(item.bytes) / Double(totalBytes)
                    HStack(spacing: 8) {
                        AppIconView(bundlePath: item.bundlePath, fallbackSymbol: item.iconSymbol, size: 18)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(L10n.t(item.name))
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
