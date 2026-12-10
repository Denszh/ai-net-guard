import Darwin
import Foundation

/// Incremental scanner for Claude Code / Codex session logs.
///
/// The old implementation read every recent `.jsonl` file whole on every poll:
/// `Data` -> `String` -> `String.split` -> two `Substring.contains` per line ->
/// `JSONSerialization` for every candidate. On an 86 MB Codex rollout that was
/// 5.4 s of CPU and 180 MB peak RSS every 15 s.
///
/// This scanner treats the logs as append-only journals:
/// - a file whose size/mtime did not change is skipped with a stat only;
/// - a file that only grew is read from its saved offset, not from byte 0;
/// - lines are split on raw bytes and only lines containing a usage marker are
///   decoded;
/// - each file's light-weight state (offset, fingerprint, per-day totals) is
///   persisted, so a relaunch starts warm.
///
/// Invariants (also covered by `SelfTest.runSessionScannerTests`):
/// 1. unchanged file -> zero bytes read, zero parses;
/// 2. append-only growth -> only appended bytes are read;
/// 3. truncate/rewrite -> full reparse, and the result equals a cold scan.
enum AISessionLogScanner {
    // MARK: - Tunables

    static let defaultSessionScanInterval: TimeInterval = 60

    static let parserVersion = 1
    static let indexSchemaVersion = 1
    static let maxFiles = 300
    static let maxBytesPerScan: Int64 = 128 * 1024 * 1024
    static let maxFullReadBytes: Int64 = 256 * 1024 * 1024
    static let maxTailReadBytes: Int64 = 64 * 1024 * 1024
    static let headBytes = 256
    static let sampleBytes = 4096
    static let samplePoints = 5
    static let chunkBytes = 1024 * 1024
    static let maxPendingBytes = 8 * 1024 * 1024

    static let usageNeedle = Array("\"usage\"".utf8)
    static let lastUsageNeedle = Array("last_token_usage".utf8)
    static let newline: UInt8 = 0x0A
    static let carriageReturn: UInt8 = 0x0D

    private static let index = SessionLogIndex()

    // MARK: - Public API

    static func scan() -> AISessionSummary {
        index.scan(roots: defaultRoots(), now: Date(), forceFull: false, useCache: true, persist: true)
    }

    static func scan(
        roots: [URL],
        now: Date = Date(),
        forceFull: Bool = false,
        useCache: Bool = true,
        persist: Bool = false
    ) -> AISessionSummary {
        index.scan(roots: roots, now: now, forceFull: forceFull, useCache: useCache, persist: persist)
    }

    static func resetCacheForTests() {
        index.reset()
    }

    static var lastScanDebug: SessionScanDebug {
        index.debugSnapshot()
    }

    static func defaultRoots() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appendingPathComponent(".claude/projects", isDirectory: true),
            home.appendingPathComponent(".codex/sessions", isDirectory: true)
        ]
    }

    static func dayKey(_ date: Date) -> String {
        SessionLogIndex.dayFormatter.string(from: date)
    }

    static func memoryRelief() {
        #if os(macOS)
        _ = malloc_zone_pressure_relief(nil, 0)
        #endif
    }
}

struct SessionScanDebug: Equatable {
    var files = 0
    var skipped = 0
    var readFiles = 0
    var bytesRead: Int64 = 0
    var parsedLines = 0
    var elapsedMs = 0
    var budgetHit = false
}

// MARK: - Index

private final class SessionLogIndex {
    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private let lock = NSLock()
    private var files: [String: SessionFileState] = [:]
    private var scanning = false
    private var loaded = false
    private var lastSummary: AISessionSummary = .empty
    private var debug = SessionScanDebug()

    private var cachedPaths: [URL] = []
    private var cachedRootsKey = ""
    private var cachedPathsAt: Date = .distantPast
    private let pathCacheTTL: TimeInterval = 60
    private var lastPersistAt: Date = .distantPast
    private var scanCursor: Int = 0

    // MARK: Scan

    func scan(
        roots: [URL],
        now: Date,
        forceFull: Bool,
        useCache: Bool,
        persist: Bool
    ) -> AISessionSummary {
        lock.lock()
        if scanning {
            let summary = lastSummary
            lock.unlock()
            return summary
        }
        scanning = true
        lock.unlock()

        defer {
            lock.lock()
            scanning = false
            lock.unlock()
        }

        let startedAt = Date()
        if persist && !loaded {
            loadIndex()
            loaded = true
        }

        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: now)
        let sevenDaysAgo = cal.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday
        let ninetyDaysAgo = cal.date(byAdding: .day, value: -89, to: startOfToday) ?? startOfToday
        let todayKey = Self.dayFormatter.string(from: startOfToday)
        let weekStartKey = Self.dayFormatter.string(from: sevenDaysAgo)
        let ninetyStartKey = Self.dayFormatter.string(from: ninetyDaysAgo)

        let listed = listFiles(roots: roots, now: now, oldestAllowed: ninetyDaysAgo, forceReload: forceFull)
        var scanDebug = SessionScanDebug()
        scanDebug.files = listed.count

        var budgetLeft = AISessionLogScanner.maxBytesPerScan

        let startIndex = listed.isEmpty ? 0 : min(scanCursor, listed.count - 1)
        for offset in 0..<listed.count {
            let index = (startIndex + offset) % listed.count
            let entry = listed[index]
            let path = entry.url.path
            let state: SessionFileState
            if let existing = files[path], existing.parserVersion == AISessionLogScanner.parserVersion {
                state = existing
            } else {
                state = SessionFileState(parserVersion: AISessionLogScanner.parserVersion, now: now)
                files[path] = state
            }
            state.lastSeen = now

            if useCache && !forceFull && state.complete
                && state.size == entry.size && state.mtimeNs == entry.mtimeNs {
                scanDebug.skipped += 1
                continue
            }

            let mode = readMode(for: state, entry: entry, useCache: useCache && !forceFull)
            let readResult = read(
                entry: entry,
                state: state,
                mode: mode,
                now: now,
                startOfToday: startOfToday,
                weekStart: sevenDaysAgo,
                budgetLeft: &budgetLeft
            )
            scanDebug.bytesRead += readResult.bytesRead
            scanDebug.parsedLines += readResult.parsedLines
            scanDebug.readFiles += 1
            if readResult.budgetHit {
                scanDebug.budgetHit = true
                scanCursor = (index + 1) % max(1, listed.count)
                break
            }
        }
        if !scanDebug.budgetHit { scanCursor = 0 }

        pruneStates(now: now, oldestDayKey: ninetyStartKey, listed: listed)
        let summary = summarize(
            listed: listed,
            todayKey: todayKey,
            weekStartKey: weekStartKey,
            ninetyStartKey: ninetyStartKey
        )
        scanDebug.elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)

        lock.lock()
        lastSummary = summary
        debug = scanDebug
        lock.unlock()

        if persist && (forceFull || Date().timeIntervalSince(lastPersistAt) >= 60) {
            saveIndex()
            lastPersistAt = Date()
        }

        AISessionLogScanner.memoryRelief()
        return summary
    }

    // MARK: Listing

    private struct ListedFile {
        let url: URL
        let size: Int64
        let mtimeNs: Int64
        let mtime: Date
    }

    private func listFiles(roots: [URL], now: Date, oldestAllowed: Date, forceReload: Bool) -> [ListedFile] {
        let rootsKey = roots.map(\.path).joined(separator: "|")
        var paths: [URL]
        if !forceReload, cachedRootsKey == rootsKey, Date().timeIntervalSince(cachedPathsAt) < pathCacheTTL {
            paths = cachedPaths
        } else {
            paths = enumerateJSONL(roots: roots)
            cachedPaths = paths
            cachedRootsKey = rootsKey
            cachedPathsAt = Date()
        }

        var result: [ListedFile] = []
        result.reserveCapacity(min(paths.count, AISessionLogScanner.maxFiles))
        for url in paths {
            var st = stat()
            guard stat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
            let mtimeNs = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
            let mtime = Date(timeIntervalSince1970: Double(mtimeNs) / 1_000_000_000)
            guard mtime >= oldestAllowed else { continue }
            result.append(ListedFile(url: url, size: Int64(st.st_size), mtimeNs: mtimeNs, mtime: mtime))
        }
        result.sort { $0.mtime > $1.mtime }
        if result.count > AISessionLogScanner.maxFiles {
            result.removeLast(result.count - AISessionLogScanner.maxFiles)
        }
        return result
    }

    private func enumerateJSONL(roots: [URL]) -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        for root in roots {
            guard fm.fileExists(atPath: root.path),
                  let enumerator = fm.enumerator(
                    at: root,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                  ) else { continue }
            for case let url as URL in enumerator {
                guard url.pathExtension.lowercased() == "jsonl" else { continue }
                out.append(url)
            }
        }
        return out
    }

    // MARK: Reading

    private enum ReadMode {
        case unchanged
        case tail
        case full
        case tailOfLargeFile(Int64)
    }

    private func readMode(for state: SessionFileState, entry: ListedFile, useCache: Bool) -> ReadMode {
        guard useCache else { return .full }
        guard state.size > 0 else {
            if entry.size > AISessionLogScanner.maxFullReadBytes {
                return .tailOfLargeFile(max(0, entry.size - AISessionLogScanner.maxTailReadBytes))
            }
            return .full
        }
        if entry.size < state.size || state.offset > entry.size || state.offset < 0 {
            return .full
        }
        if !state.complete {
            // A budget-limited read stopped mid-file. Resume from the saved
            // offset while the prefix we fingerprinted is still intact.
            if state.offset > 0, fingerprintMatches(path: entry.url.path, expected: state) {
                return .tail
            }
            return entry.size > AISessionLogScanner.maxFullReadBytes
                ? .tailOfLargeFile(max(0, entry.size - AISessionLogScanner.maxTailReadBytes))
                : .full
        }
        if entry.size == state.size {
            if entry.mtimeNs == state.mtimeNs { return .unchanged }
            return fingerprintMatches(path: entry.url.path, expected: state) ? .unchanged : .full
        }
        if fingerprintMatches(path: entry.url.path, expected: state) {
            return .tail
        }
        return .full
    }

    private struct ReadOutcome {
        var bytesRead: Int64 = 0
        var parsedLines = 0
        var budgetHit = false
        var completed = false
    }

    private func read(
        entry: ListedFile,
        state: SessionFileState,
        mode: ReadMode,
        now: Date,
        startOfToday: Date,
        weekStart: Date,
        budgetLeft: inout Int64
    ) -> ReadOutcome {
        var outcome = ReadOutcome()

        if case .unchanged = mode {
            outcome.completed = true
            return outcome
        }

        var start: Int64 = 0
        var skipPartialFirstLine = false
        switch mode {
        case .full:
            start = 0
            state.days.removeAll(keepingCapacity: true)
            state.lastModel = nil
            state.lastModelAt = nil
            state.pending.removeAll(keepingCapacity: true)
            state.offset = 0
            state.complete = false
        case .tail:
            // Re-read the pending partial line from disk instead of keeping a
            // copy in the buffer: the offset already points at its first byte.
            start = state.offset
            state.pending.removeAll(keepingCapacity: true)
        case .tailOfLargeFile(let offset):
            start = offset
            skipPartialFirstLine = offset > 0
            state.days.removeAll(keepingCapacity: true)
            state.lastModel = nil
            state.lastModelAt = nil
            state.pending.removeAll(keepingCapacity: true)
            state.offset = offset
            state.complete = false
        case .unchanged:
            break
        }

        guard let handle = try? FileHandle(forReadingFrom: entry.url) else {
            state.complete = false
            return outcome
        }
        defer { try? handle.close() }

        do {
            try handle.seek(toOffset: UInt64(start))
        } catch {
            state.complete = false
            return outcome
        }

        var buffer = state.pending
        state.pending.removeAll(keepingCapacity: true)
        if skipPartialFirstLine {
            var skipping = true
            while skipping {
                guard let chunk = try? handle.read(upToCount: AISessionLogScanner.chunkBytes), !chunk.isEmpty else {
                    state.complete = true
                    state.size = entry.size
                    state.mtimeNs = entry.mtimeNs
                    state.offset = entry.size
                    updateFingerprint(path: entry.url.path, size: entry.size, state: state)
                    outcome.completed = true
                    return outcome
                }
                outcome.bytesRead += Int64(chunk.count)
                budgetLeft -= Int64(chunk.count)
                if let idx = chunk.firstIndex(of: AISessionLogScanner.newline) {
                    let after = chunk.index(after: idx)
                    buffer.append(chunk[after...])
                    start += Int64(chunk.distance(from: chunk.startIndex, to: after))
                    skipping = false
                } else {
                    start += Int64(chunk.count)
                }
                if budgetLeft <= 0 {
                    outcome.budgetHit = true
                    state.offset = start
                    state.pending = buffer.count <= AISessionLogScanner.maxPendingBytes ? buffer : Data()
                    state.size = entry.size
                    state.mtimeNs = entry.mtimeNs
                    state.complete = false
                    updateFingerprint(path: entry.url.path, size: entry.size, state: state)
                    return outcome
                }
            }
        }

        var consumed = Int64(0)
        while true {
            let chunk: Data
            do {
                guard let next = try handle.read(upToCount: AISessionLogScanner.chunkBytes), !next.isEmpty else {
                    break
                }
                chunk = next
            } catch {
                state.complete = false
                return outcome
            }

            outcome.bytesRead += Int64(chunk.count)
            budgetLeft -= Int64(chunk.count)
            consumed += Int64(chunk.count)
            buffer.append(chunk)

            let processed = processCompleteLines(
                buffer: buffer,
                state: state,
                fallbackDate: entry.mtime,
                now: now,
                startOfToday: startOfToday,
                weekStart: weekStart,
                parsedLines: &outcome.parsedLines
            )
            if processed > 0 {
                buffer = Data(buffer[processed...])
            }

            if budgetLeft <= 0 {
                outcome.budgetHit = true
                state.offset = start + consumed - Int64(buffer.count)
                state.pending = buffer.count <= AISessionLogScanner.maxPendingBytes ? buffer : Data()
                state.size = entry.size
                state.mtimeNs = entry.mtimeNs
                state.complete = false
                updateFingerprint(path: entry.url.path, size: entry.size, state: state)
                return outcome
            }
        }

        // A session file may end without a trailing newline. Decode it once
        // when it is valid JSON, so the last event is not lost.
        if !buffer.isEmpty,
           consumeTrailingLine(
                buffer: buffer,
                state: state,
                fallbackDate: entry.mtime,
                now: now,
                startOfToday: startOfToday,
                weekStart: weekStart,
                parsedLines: &outcome.parsedLines
           ) {
            buffer.removeAll(keepingCapacity: true)
        }

        state.pending = buffer.count <= AISessionLogScanner.maxPendingBytes ? buffer : Data()
        state.offset = start + consumed - Int64(buffer.count)
        state.size = entry.size
        state.mtimeNs = entry.mtimeNs
        state.complete = true
        updateFingerprint(path: entry.url.path, size: entry.size, state: state)
        outcome.completed = true
        return outcome
    }

    /// Processes every complete `\n`-terminated line in `buffer`, returns the
    /// number of bytes consumed (through the last newline).
    private func processCompleteLines(
        buffer: Data,
        state: SessionFileState,
        fallbackDate: Date,
        now: Date,
        startOfToday: Date,
        weekStart: Date,
        parsedLines: inout Int
    ) -> Int {
        var consumed = 0
        buffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let count = raw.count
            var lineStart = 0
            var i = 0
            while i < count {
                if base[i] == AISessionLogScanner.newline {
                    let length = i - lineStart
                    if length > 0 {
                        if processLine(
                            base: base + lineStart,
                            length: length,
                            state: state,
                            fallbackDate: fallbackDate,
                            now: now,
                            startOfToday: startOfToday,
                            weekStart: weekStart
                        ) {
                            parsedLines += 1
                        }
                    }
                    lineStart = i + 1
                }
                i += 1
            }
            consumed = lineStart
        }
        return consumed
    }

    /// Returns true when the line was decoded as a usage event.
    private func processLine(
        base: UnsafePointer<UInt8>,
        length: Int,
        state: SessionFileState,
        fallbackDate: Date,
        now: Date,
        startOfToday: Date,
        weekStart: Date
    ) -> Bool {
        var len = length
        if len > 0 && base[len - 1] == AISessionLogScanner.carriageReturn {
            len -= 1
        }
        guard len > 0 else { return false }
        guard len <= AISessionLogScanner.maxPendingBytes else { return false }

        let usage = AISessionLogScanner.usageNeedle
        let lastUsage = AISessionLogScanner.lastUsageNeedle
        let hit = usage.withUnsafeBytes { needle -> Bool in
            guard let ptr = needle.baseAddress else { return false }
            return memmem(base, len, ptr, needle.count) != nil
        } || lastUsage.withUnsafeBytes { needle -> Bool in
            guard let ptr = needle.baseAddress else { return false }
            return memmem(base, len, ptr, needle.count) != nil
        }
        guard hit else { return false }

        let data = Data(bytes: base, count: len)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }

        var msgDate = fallbackDate
        if let ts = obj["timestamp"] as? String, !ts.isEmpty {
            if let parsed = Self.isoFractional.date(from: ts) ?? Self.isoPlain.date(from: ts) {
                msgDate = parsed
            }
        }
        guard msgDate >= weekStart else { return false }

        var usageDict: [String: Any]?
        var modelName: String?
        if let msg = obj["message"] as? [String: Any] {
            usageDict = msg["usage"] as? [String: Any]
            modelName = msg["model"] as? String
        } else if let payload = obj["payload"] as? [String: Any],
                  let info = payload["info"] as? [String: Any],
                  let last = info["last_token_usage"] as? [String: Any] {
            usageDict = last
        }
        guard let usageDict else { return false }

        let inTok = intValue(usageDict["input_tokens"])
        let outTok = intValue(usageDict["output_tokens"])
        let cacheTok = intValue(usageDict["cache_read_input_tokens"])
            + intValue(usageDict["cache_creation_input_tokens"])
            + intValue(usageDict["cached_input_tokens"])
        let totalTok = inTok + outTok + cacheTok
        guard totalTok > 0 else { return false }

        let key = Self.dayFormatter.string(from: msgDate)
        var day = state.days[key] ?? SessionDayUsage()
        day.turns += 1
        day.inputTokens += inTok
        day.outputTokens += outTok
        day.cacheTokens += cacheTok
        state.days[key] = day

        if let modelName, !modelName.isEmpty {
            if state.lastModelAt == nil || msgDate >= state.lastModelAt! {
                state.lastModel = modelName
                state.lastModelAt = msgDate
            }
        }
        return true
    }

    private func consumeTrailingLine(
        buffer: Data,
        state: SessionFileState,
        fallbackDate: Date,
        now: Date,
        startOfToday: Date,
        weekStart: Date,
        parsedLines: inout Int
    ) -> Bool {
        guard !buffer.isEmpty, buffer.count <= AISessionLogScanner.maxPendingBytes else { return false }
        guard (try? JSONSerialization.jsonObject(with: buffer)) != nil else { return false }
        buffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            if processLine(
                base: base,
                length: raw.count,
                state: state,
                fallbackDate: fallbackDate,
                now: now,
                startOfToday: startOfToday,
                weekStart: weekStart
            ) {
                parsedLines += 1
            }
        }
        return true
    }

    private func intValue(_ any: Any?) -> Int {
        switch any {
        case let n as NSNumber: return n.intValue
        case let i as Int: return i
        case let d as Double: return Int(d)
        case let s as String: return Int(s) ?? 0
        default: return 0
        }
    }

    // MARK: Fingerprint

    private func fingerprintMatches(path: String, expected: SessionFileState) -> Bool {
        guard expected.size > 0, !expected.sampleHashes.isEmpty else { return false }
        guard let actual = fingerprint(path: path, size: expected.size) else { return false }
        return actual.head == expected.headHash && actual.samples == expected.sampleHashes
    }

    private func updateFingerprint(path: String, size: Int64, state: SessionFileState) {
        guard let actual = fingerprint(path: path, size: size) else {
            state.headHash = 0
            state.sampleHashes = []
            return
        }
        state.headHash = actual.head
        state.sampleHashes = actual.samples
    }

    private func fingerprint(path: String, size: Int64) -> (head: UInt64, samples: [UInt64])? {
        guard size > 0 else { return (0, []) }
        guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return nil }
        defer { try? handle.close() }

        let sampleLength = Int(min(Int64(AISessionLogScanner.sampleBytes), size))
        guard sampleLength > 0 else { return (0, []) }

        var offsets: [Int64] = [0]
        let maxOffset = size - Int64(sampleLength)
        if maxOffset > 0 {
            offsets = [0, maxOffset / 4, maxOffset / 2, maxOffset * 3 / 4, maxOffset]
        }
        offsets = Array(Set(offsets)).sorted().prefix(AISessionLogScanner.samplePoints).map { $0 }

        var head: UInt64 = 0
        var samples: [UInt64] = []
        samples.reserveCapacity(offsets.count)
        for offset in offsets {
            guard (try? handle.seek(toOffset: UInt64(offset))) != nil,
                  let data = try? handle.read(upToCount: sampleLength),
                  !data.isEmpty else { continue }
            let hash = fnv1a(data)
            if offset == 0 {
                let headLen = min(AISessionLogScanner.headBytes, data.count)
                head = fnv1a(data.prefix(headLen))
            }
            samples.append(hash)
        }
        guard !samples.isEmpty else { return nil }
        return (head, samples)
    }

    private func fnv1a(_ data: Data) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for byte in bytes {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01b3
            }
        }
        return hash
    }

    // MARK: Aggregation

    private func pruneStates(now: Date, oldestDayKey: String, listed: [ListedFile]) {
        let live = Set(listed.map(\.url.path))
        for path in Array(files.keys) {
            guard let state = files[path] else { continue }
            state.days = state.days.filter { $0.key >= oldestDayKey }
            if !live.contains(path) && now.timeIntervalSince(state.lastSeen) > 7 * 24 * 3600 {
                files.removeValue(forKey: path)
            }
        }
    }

    private func summarize(listed: [ListedFile], todayKey: String, weekStartKey: String, ninetyStartKey: String) -> AISessionSummary {
        var todayTurns = 0
        var weekTurns = 0
        var todaySessions = 0
        var weekSessions = 0
        var todayIn = 0
        var todayOut = 0
        var todayCache = 0
        var weekTotal = 0
        var latestModel: String?
        var latestModelAt: Date?
        var dailyBuckets: [String: AIDailySessionBucket] = [:]

        for entry in listed {
            guard let state = files[entry.url.path] else { continue }
            let sessionKey = entry.url.deletingPathExtension().lastPathComponent
            var fileHasWeek = false
            var fileHasToday = false
            for (key, day) in state.days where key >= ninetyStartKey {
                guard day.turns > 0 else { continue }
                let totalTok = day.inputTokens + day.outputTokens + day.cacheTokens

                var bucket = dailyBuckets[key] ?? AIDailySessionBucket()
                bucket.turns += day.turns
                bucket.totalTokens += totalTok
                bucket.sessionKeys.insert(sessionKey)
                dailyBuckets[key] = bucket

                if key >= weekStartKey {
                    fileHasWeek = true
                    weekTurns += day.turns
                    weekTotal += totalTok
                }
                if key >= todayKey {
                    fileHasToday = true
                    todayTurns += day.turns
                    todayIn += day.inputTokens
                    todayOut += day.outputTokens
                    todayCache += day.cacheTokens
                }
            }
            if fileHasWeek { weekSessions += 1 }
            if fileHasToday { todaySessions += 1 }
            if let model = state.lastModel, let at = state.lastModelAt {
                if latestModelAt == nil || at > latestModelAt! {
                    latestModel = model
                    latestModelAt = at
                }
            }
        }

        return AISessionSummary(
            todayTurns: todayTurns,
            weekTurns: weekTurns,
            todaySessions: todaySessions,
            weekSessions: weekSessions,
            todayInputTokens: todayIn,
            todayOutputTokens: todayOut,
            todayCacheReadTokens: todayCache,
            weekTotalTokens: weekTotal,
            lastActiveModel: latestModel,
            scannedFiles: listed.count,
            dailyBuckets: dailyBuckets
        )
    }

    // MARK: Persistence

    private struct PersistedIndex: Codable {
        var version: Int
        var parserVersion: Int
        var files: [String: PersistedFile]
    }

    private struct PersistedFile: Codable {
        var size: Int64
        var mtimeNs: Int64
        var headHash: UInt64
        var sampleHashes: [UInt64]
        var offset: Int64
        var pending: Data
        var days: [String: SessionDayUsage]
        var lastModel: String?
        var lastModelAt: Double?
        var lastSeen: Double
        var complete: Bool
    }

    private static var indexURL: URL {
        ConfigStore.appSupportDir.appendingPathComponent("session-index-v1.json")
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: Self.indexURL),
              data.count <= 8 * 1024 * 1024,
              let decoded = try? JSONDecoder().decode(PersistedIndex.self, from: data),
              decoded.version == AISessionLogScanner.indexSchemaVersion,
              decoded.parserVersion == AISessionLogScanner.parserVersion else {
            return
        }
        var restored: [String: SessionFileState] = [:]
        restored.reserveCapacity(decoded.files.count)
        for (path, persisted) in decoded.files {
            let state = SessionFileState(parserVersion: decoded.parserVersion, now: Date())
            state.size = persisted.size
            state.mtimeNs = persisted.mtimeNs
            state.headHash = persisted.headHash
            state.sampleHashes = persisted.sampleHashes
            state.offset = persisted.offset
            state.pending = persisted.pending
            state.days = persisted.days
            state.lastModel = persisted.lastModel
            state.lastModelAt = persisted.lastModelAt.map { Date(timeIntervalSince1970: $0) }
            state.lastSeen = Date(timeIntervalSince1970: persisted.lastSeen)
            state.complete = persisted.complete
            restored[path] = state
        }
        files = restored
    }

    private func saveIndex() {
        var persisted: [String: PersistedFile] = [:]
        persisted.reserveCapacity(files.count)
        for (path, state) in files {
            persisted[path] = PersistedFile(
                size: state.size,
                mtimeNs: state.mtimeNs,
                headHash: state.headHash,
                sampleHashes: state.sampleHashes,
                offset: state.offset,
                pending: state.pending,
                days: state.days,
                lastModel: state.lastModel,
                lastModelAt: state.lastModelAt?.timeIntervalSince1970,
                lastSeen: state.lastSeen.timeIntervalSince1970,
                complete: state.complete
            )
        }
        let payload = PersistedIndex(
            version: AISessionLogScanner.indexSchemaVersion,
            parserVersion: AISessionLogScanner.parserVersion,
            files: persisted
        )
        guard let data = try? JSONEncoder().encode(payload), data.count <= 8 * 1024 * 1024 else { return }
        let dir = ConfigStore.appSupportDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: Self.indexURL, options: Data.WritingOptions.atomic)
    }

    func reset() {
        lock.lock()
        files.removeAll()
        loaded = true
        lastSummary = .empty
        debug = SessionScanDebug()
        cachedPaths = []
        cachedRootsKey = ""
        cachedPathsAt = .distantPast
        lastPersistAt = .distantPast
        lock.unlock()
    }

    func debugSnapshot() -> SessionScanDebug {
        lock.lock()
        defer { lock.unlock() }
        return debug
    }
}

private struct SessionDayUsage: Codable {
    var turns = 0
    var inputTokens = 0
    var outputTokens = 0
    var cacheTokens = 0
}

private final class SessionFileState {
    var size: Int64 = 0
    var mtimeNs: Int64 = 0
    var headHash: UInt64 = 0
    var sampleHashes: [UInt64] = []
    var offset: Int64 = 0
    var pending = Data()
    var days: [String: SessionDayUsage] = [:]
    var lastModel: String?
    var lastModelAt: Date?
    var parserVersion: Int
    var complete = false
    var lastSeen: Date

    init(parserVersion: Int, now: Date) {
        self.parserVersion = parserVersion
        self.lastSeen = now
    }
}

