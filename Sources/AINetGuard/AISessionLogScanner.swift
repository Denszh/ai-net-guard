import Foundation

enum AISessionLogScanner {
    static func scan() -> AISessionSummary {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let roots = [
            home.appendingPathComponent(".claude/projects", isDirectory: true),
            home.appendingPathComponent(".codex/sessions", isDirectory: true)
        ]

        let cal = Calendar.current
        let now = Date()
        let startOfToday = cal.startOfDay(for: now)
        let sevenDaysAgo = cal.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday
        let ninetyDaysAgo = cal.date(byAdding: .day, value: -89, to: startOfToday) ?? startOfToday

        var recentFiles: [(url: URL, mtime: Date)] = []

        for root in roots {
            guard fm.fileExists(atPath: root.path),
                  let enumerator = fm.enumerator(
                    at: root,
                    includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                    options: [.skipsHiddenFiles]
                  ) else { continue }

            for case let fileURL as URL in enumerator {
                guard fileURL.pathExtension == "jsonl" else { continue }
                guard let vals = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                      vals.isRegularFile == true,
                      let mtime = vals.contentModificationDate,
                      mtime >= ninetyDaysAgo else { continue }
                recentFiles.append((fileURL, mtime))
            }
        }

        if recentFiles.isEmpty {
            return .empty
        }

        recentFiles.sort { $0.mtime > $1.mtime }
        let capped = recentFiles.prefix(300)

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoNoFrac = ISO8601DateFormatter()
        isoNoFrac.formatOptions = [.withInternetDateTime]

        var todayTurns = 0
        var weekTurns = 0
        var todaySessionFiles = Set<String>()
        var weekSessionFiles = Set<String>()
        var todayIn = 0
        var todayOut = 0
        var todayCache = 0
        var weekTotal = 0
        var dailyBuckets: [String: AIDailySessionBucket] = [:]
        var latestModel: String?
        var latestModelTime: Date = .distantPast

        for (fileURL, mtime) in capped {
            let sessionKey = fileURL.deletingPathExtension().lastPathComponent
            guard let data = try? Data(contentsOf: fileURL),
                  let text = String(data: data, encoding: .utf8) else { continue }

            var fileHasTodayTurn = false
            var fileHasWeekTurn = false

            for rawLine in text.split(separator: "\n") {
                guard rawLine.contains("\"usage\"") || rawLine.contains("\"assistant\"") else { continue }
                guard let lineData = rawLine.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else { continue }

                let msgDate: Date = {
                    if let ts = obj["timestamp"] as? String {
                        return iso.date(from: ts) ?? isoNoFrac.date(from: ts) ?? mtime
                    }
                    return mtime
                }()

                guard msgDate >= ninetyDaysAgo else { continue }

                var usageDict: [String: Any]?
                var modelName: String?

                if let msg = obj["message"] as? [String: Any] {
                    usageDict = msg["usage"] as? [String: Any]
                    modelName = msg["model"] as? String
                } else if let payload = obj["payload"] as? [String: Any],
                          let info = payload["info"] as? [String: Any],
                          let lastUsage = info["last_token_usage"] as? [String: Any] {
                    usageDict = lastUsage
                }

                guard let usage = usageDict else { continue }

                let inTok = (usage["input_tokens"] as? Int) ?? 0
                let outTok = (usage["output_tokens"] as? Int) ?? 0
                let cacheTok = ((usage["cache_read_input_tokens"] as? Int) ?? 0)
                    + ((usage["cache_creation_input_tokens"] as? Int) ?? 0)
                    + ((usage["cached_input_tokens"] as? Int) ?? 0)

                let totalTok = inTok + outTok + cacheTok
                guard totalTok > 0 else { continue }

                let dayKey = StatsStore.dateKey(for: msgDate)
                var bucket = dailyBuckets[dayKey] ?? AIDailySessionBucket()
                bucket.turns += 1
                bucket.totalTokens += totalTok
                bucket.sessionKeys.insert(sessionKey)
                dailyBuckets[dayKey] = bucket

                if msgDate >= sevenDaysAgo {
                    weekTurns += 1
                    weekTotal += totalTok
                    fileHasWeekTurn = true
                }

                if msgDate >= startOfToday {
                    todayTurns += 1
                    todayIn += inTok
                    todayOut += outTok
                    todayCache += cacheTok
                    fileHasTodayTurn = true
                }

                if let m = modelName, !m.isEmpty, msgDate >= latestModelTime {
                    latestModelTime = msgDate
                    latestModel = m
                }
            }

            if fileHasWeekTurn { weekSessionFiles.insert(sessionKey) }
            if fileHasTodayTurn { todaySessionFiles.insert(sessionKey) }
        }

        return AISessionSummary(
            todayTurns: todayTurns,
            weekTurns: weekTurns,
            todaySessions: todaySessionFiles.count,
            weekSessions: weekSessionFiles.count,
            todayInputTokens: todayIn,
            todayOutputTokens: todayOut,
            todayCacheReadTokens: todayCache,
            weekTotalTokens: weekTotal,
            lastActiveModel: latestModel,
            scannedFiles: capped.count,
            dailyBuckets: dailyBuckets
        )
    }
}
