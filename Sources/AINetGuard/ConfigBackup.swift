import Foundation

struct BackupFileEntry: Codable, Equatable {
    let originalPath: String
    let backupFilename: String
    let existedBefore: Bool
}

struct BackupRecord: Codable, Identifiable, Equatable {
    let id: String
    let createdAt: Date
    let reason: String
    let files: [BackupFileEntry]
}

enum ConfigBackup {
    static let maxRetainedRecords = 20

    static var defaultBaseDir: URL {
        ConfigStore.appSupportDir.appendingPathComponent("backups", isDirectory: true)
    }

    private static func journalURL(in baseDir: URL) -> URL {
        baseDir.appendingPathComponent("journal.json")
    }

    static func claudeSettingsURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/settings.json")
    }

    static func snapshot(
        reason: String,
        paths: [URL],
        baseDir: URL = defaultBaseDir
    ) -> BackupRecord? {
        let fm = FileManager.default
        var seen = Set<String>()
        var uniquePaths: [URL] = []
        for p in paths where seen.insert(p.path).inserted {
            uniquePaths.append(p)
        }
        guard !uniquePaths.isEmpty else { return nil }

        let id = "\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(6))"
        let recordDir = baseDir.appendingPathComponent(id, isDirectory: true)

        do {
            try fm.createDirectory(at: recordDir, withIntermediateDirectories: true)
            var entries: [BackupFileEntry] = []
            for (index, url) in uniquePaths.enumerated() {
                let existed = fm.fileExists(atPath: url.path)
                let backupName = String(format: "%02d-%@", index, url.lastPathComponent)
                if existed {
                    let data = try Data(contentsOf: url)
                    try data.write(to: recordDir.appendingPathComponent(backupName), options: .atomic)
                }
                entries.append(BackupFileEntry(
                    originalPath: url.path,
                    backupFilename: backupName,
                    existedBefore: existed
                ))
            }

            let record = BackupRecord(id: id, createdAt: Date(), reason: reason, files: entries)
            var history = loadJournal(baseDir: baseDir)
            if let last = history.last,
               last.reason == reason,
               Date().timeIntervalSince(last.createdAt) < 120,
               last.files.map(\.originalPath) == entries.map(\.originalPath) {
                // Coalesce rapid repeated mutations on the same target within 2 minutes,
                // keeping the pre-burst snapshot so `fix undo` restores the clean prior state.
                try? fm.removeItem(at: recordDir)
                return last
            }
            history.append(record)
            if history.count > maxRetainedRecords {
                let dropped = history.prefix(history.count - maxRetainedRecords)
                for old in dropped {
                    try? fm.removeItem(at: baseDir.appendingPathComponent(old.id, isDirectory: true))
                }
                history = Array(history.suffix(maxRetainedRecords))
            }
            try saveJournal(history, baseDir: baseDir)
            return record
        } catch {
            fputs("AINetGuard ConfigBackup snapshot error: \(error.localizedDescription)\n", stderr)
            return nil
        }
    }

    static func list(baseDir: URL = defaultBaseDir) -> [BackupRecord] {
        loadJournal(baseDir: baseDir).reversed()
    }

    static func undoLast(baseDir: URL = defaultBaseDir) -> Result<String, Error> {
        let fm = FileManager.default
        var history = loadJournal(baseDir: baseDir)
        guard let latest = history.popLast() else {
            return .failure(NSError(
                domain: "AINetGuard.ConfigBackup",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "暂无可回滚的配置变更记录"]
            ))
        }

        let recordDir = baseDir.appendingPathComponent(latest.id, isDirectory: true)
        var restoredSummaries: [String] = []
        do {
            for entry in latest.files {
                let targetURL = URL(fileURLWithPath: entry.originalPath)
                let displayPath = shortenHome(entry.originalPath)
                if entry.existedBefore {
                    let backupFileURL = recordDir.appendingPathComponent(entry.backupFilename)
                    let data = try Data(contentsOf: backupFileURL)
                    try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: targetURL, options: .atomic)
                    restoredSummaries.append("已还原 \(displayPath)")
                } else {
                    if fm.fileExists(atPath: targetURL.path) {
                        try fm.removeItem(at: targetURL)
                    }
                    restoredSummaries.append("已移除新建文件 \(displayPath)")
                }
            }
            try? fm.removeItem(at: recordDir)
            try saveJournal(history, baseDir: baseDir)
            let joined = restoredSummaries.joined(separator: "、")
            return .success("已撤销「\(latest.reason)」：\(joined)")
        } catch {
            return .failure(error)
        }
    }

    static func shortenHome(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }

    private static func loadJournal(baseDir: URL) -> [BackupRecord] {
        let url = journalURL(in: baseDir)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([BackupRecord].self, from: data)) ?? []
    }

    private static func saveJournal(_ records: [BackupRecord], baseDir: URL) throws {
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(records)
        try data.write(to: journalURL(in: baseDir), options: .atomic)
    }
}
