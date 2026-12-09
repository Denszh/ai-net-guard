import Foundation

enum StatsStore {
    static var statsURL: URL {
        ConfigStore.appSupportDir.appendingPathComponent("stats.json")
    }

    private static let keyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func dateKey(for date: Date = Date()) -> String {
        keyFormatter.string(from: date)
    }

    static func load() -> [String: DailyStatsRecord] {
        guard FileManager.default.fileExists(atPath: statsURL.path),
              let data = try? Data(contentsOf: statsURL),
              let decoded = try? JSONDecoder().decode([String: DailyStatsRecord].self, from: data) else {
            return [:]
        }
        return decoded
    }

    static func save(_ stats: [String: DailyStatsRecord]) {
        do {
            try FileManager.default.createDirectory(at: ConfigStore.appSupportDir, withIntermediateDirectories: true)
            let cutoff = keyFormatter.string(from: Calendar.current.date(byAdding: .day, value: -90, to: Date()) ?? Date())
            let pruned = stats.filter { $0.key >= cutoff }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(pruned)
            try data.write(to: statsURL, options: .atomic)
        } catch {
            fputs("AINetGuard StatsStore save error: \(error)\n", stderr)
        }
    }

    static func recordSample(
        in stats: inout [String: DailyStatsRecord],
        date: Date = Date(),
        deltaInByApp: [String: UInt64],
        deltaOutByApp: [String: UInt64],
        appNames: [String: String],
        activeSessionIds: [String],
        hasLeak: Bool,
        leakEventsCount: Int,
        durationSeconds: Double
    ) {
        let key = dateKey(for: date)
        var rec = stats[key] ?? DailyStatsRecord(dateKey: key)

        for (appId, bytesIn) in deltaInByApp {
            rec.totalBytesIn &+= bytesIn
            rec.bytesByApp[appId, default: 0] &+= bytesIn
        }
        for (appId, bytesOut) in deltaOutByApp {
            rec.totalBytesOut &+= bytesOut
            rec.bytesByApp[appId, default: 0] &+= bytesOut
        }
        for (appId, name) in appNames {
            rec.appNames[appId] = name
        }
        for sid in activeSessionIds {
            if rec.sessionIds.count < 2000 {
                rec.sessionIds.insert(sid)
            }
        }
        if hasLeak {
            rec.leakSamples += 1
        } else {
            rec.safeSamples += 1
        }
        rec.leakEvents += leakEventsCount
        rec.monitoredSeconds += durationSeconds
        stats[key] = rec
    }

    static func recordProbeLatency(in stats: inout [String: DailyStatsRecord], latencyMs: Int, date: Date = Date()) {
        let key = dateKey(for: date)
        var rec = stats[key] ?? DailyStatsRecord(dateKey: key)
        rec.latencySumMs += latencyMs
        rec.latencyCount += 1
        stats[key] = rec
    }

    static func dailySeries(from stats: [String: DailyStatsRecord], days: Int = 7) -> [DailyStatsRecord] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let start = cal.date(byAdding: .day, value: -(max(1, days) - 1), to: today) ?? today
        return dateRangeSeries(from: stats, startDate: start, endDate: today)
    }

    static func dateRangeSeries(
        from stats: [String: DailyStatsRecord],
        startDate: Date,
        endDate: Date
    ) -> [DailyStatsRecord] {
        let cal = Calendar.current
        let d1 = cal.startOfDay(for: startDate)
        let d2 = cal.startOfDay(for: endDate)
        let start = min(d1, d2)
        let end = max(d1, d2)

        var result: [DailyStatsRecord] = []
        var cursor = start
        var steps = 0
        while cursor <= end && steps < 366 {
            let key = dateKey(for: cursor)
            result.append(stats[key] ?? DailyStatsRecord(dateKey: key))
            guard let next = cal.date(byAdding: .day, value: 1, to: cursor), next > cursor else { break }
            cursor = next
            steps += 1
        }
        return result
    }
}
