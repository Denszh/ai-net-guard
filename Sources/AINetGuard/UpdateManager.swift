import AppKit
import CryptoKit
import Foundation

/// Syrtis-inspired zero-dependency GitHub Releases auto-updater:
/// - Background silent check 5s after launch and every 6 hours when running from an `.app` bundle
/// - Proxy-aware HTTP fetching (uses active local proxy first, then falls back to direct)
/// - SemVer comparison (stable & prerelease channel support)
/// - SHA-256 asset verification, quarantine removal, atomic bundle swap, and clean relaunch
@MainActor
final class UpdateManager: ObservableObject {
    static let shared = UpdateManager()

    nonisolated static let repoOwner = "Denszh"
    nonisolated static let repoName = "ai-net-guard"

    enum UpdateState: Equatable {
        case idle
        case checking
        case upToDate(Date)
        case available(UpdateReleaseInfo)
        case downloading(Double, UpdateReleaseInfo)
        case installing(UpdateReleaseInfo)
        case error(String)
    }

    @Published private(set) var state: UpdateState = .idle
    @Published private(set) var availableUpdate: UpdateReleaseInfo? = nil
    @Published private(set) var lastCheckedAt: Date? = nil

    private var backgroundTask: Task<Void, Never>?
    private weak var observedEngine: MonitorEngine?

    nonisolated static var isBundleAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    nonisolated static var currentVersion: String {
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return v
        }
        return CLIRunner.version
    }

    private init() {}

    // MARK: - Background Scheduling (Syrtis-style 5s initial + 6h cadence)

    func startBackgroundChecks(engine: MonitorEngine) {
        observedEngine = engine
        backgroundTask?.cancel()
        backgroundTask = nil

        guard Self.isBundleAvailable, engine.settings.autoCheckUpdates else {
            return
        }

        backgroundTask = Task { [weak self, weak engine] in
            // Let MonitorEngine discover local proxy first before initial probe.
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            while !Task.isCancelled {
                guard let self, let engine else { break }
                if engine.settings.autoCheckUpdates {
                    let proxyHost = engine.tunnelHealth.proxyPortOpen ? engine.tunnelHealth.detectedProxyHost : nil
                    let proxyPort = engine.tunnelHealth.proxyPortOpen ? engine.tunnelHealth.detectedProxyPort : nil
                    await self.checkForUpdates(
                        manual: false,
                        includePrerelease: engine.settings.receiveBetaUpdates,
                        proxyHost: proxyHost,
                        proxyPort: proxyPort
                    )
                }
                try? await Task.sleep(nanoseconds: 6 * 3600 * 1_000_000_000)
            }
        }
    }

    func rescheduleBackgroundChecks(engine: MonitorEngine) {
        if engine.settings.autoCheckUpdates {
            if backgroundTask == nil {
                startBackgroundChecks(engine: engine)
            }
        } else {
            backgroundTask?.cancel()
            backgroundTask = nil
        }
    }

    // MARK: - Check & Install (UI Async)

    func checkForUpdates(
        manual: Bool,
        includePrerelease: Bool,
        proxyHost: String?,
        proxyPort: Int?
    ) async {
        switch state {
        case .checking, .downloading, .installing:
            return
        default:
            break
        }

        state = .checking
        let pHost = proxyHost
        let pPort = proxyPort
        let beta = includePrerelease

        let result = await Task.detached(priority: .utility) { () -> Result<UpdateReleaseInfo?, Error> in
            Self.fetchLatestReleaseSync(includePrerelease: beta, proxyHost: pHost, proxyPort: pPort)
        }.value

        let now = Date()
        switch result {
        case .success(let release):
            lastCheckedAt = now
            if let release, Self.isNewerVersion(release.version, than: Self.currentVersion) {
                availableUpdate = release
                state = .available(release)
            } else {
                availableUpdate = nil
                state = .upToDate(now)
            }
        case .failure(let err):
            if manual {
                state = .error(err.localizedDescription)
            } else if let existing = availableUpdate {
                state = .available(existing)
            } else {
                state = .idle
            }
        }
    }

    func downloadAndInstallUpdate(proxyHost: String?, proxyPort: Int?) async {
        guard let release = availableUpdate, let asset = release.asset else {
            state = .error("当前版本未找到可下载的 macOS 安装包")
            return
        }
        switch state {
        case .checking, .downloading, .installing:
            return
        default:
            break
        }

        state = .downloading(0.0, release)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ainetguard-update-\(UUID().uuidString)", isDirectory: true)
        let zipURL = tempDir.appendingPathComponent(asset.name)

        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let data = try await downloadBytesWithProgress(
                from: asset.downloadURL,
                expectedBytes: asset.size,
                proxyHost: proxyHost,
                proxyPort: proxyPort
            ) { [weak self] fraction in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if case .downloading = self.state {
                        self.state = .downloading(fraction, release)
                    }
                }
            }

            if let expectedSHA = asset.sha256Digest, !expectedSHA.isEmpty {
                let actualSHA = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard actualSHA.lowercased() == expectedSHA.lowercased() else {
                    try? FileManager.default.removeItem(at: tempDir)
                    state = .error("安装包 SHA-256 校验失败，已中止更新")
                    return
                }
            }

            try data.write(to: zipURL, options: .atomic)
            state = .installing(release)

            let targetApp = Self.resolveTargetAppURL()
            let installRes = await Task.detached(priority: .userInitiated) { () -> Result<URL, Error> in
                Self.prepareStagedBundle(zipURL: zipURL, workDir: tempDir)
            }.value

            let stagedApp: URL
            switch installRes {
            case .success(let appURL):
                stagedApp = appURL
            case .failure(let err):
                try? FileManager.default.removeItem(at: tempDir)
                state = .error(err.localizedDescription)
                return
            }

            let targetParent = targetApp.deletingLastPathComponent()
            guard FileManager.default.isWritableFile(atPath: targetParent.path) else {
                NSWorkspace.shared.activateFileViewerSelecting([stagedApp])
                state = .error("无权写入 \(targetParent.path)，已在 Finder 打开新版本包，请手动拖入替换")
                return
            }

            try Self.spawnSwapAndRelaunch(
                stagedApp: stagedApp,
                targetApp: targetApp,
                cleanupDir: tempDir,
                waitForPID: getpid()
            )

            MonitorEngine.activeShared?.resumeAllFrozenApps()
            MonitorEngine.activeShared?.flushStats()
            NSApplication.shared.terminate(nil)
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            state = .error("下载更新失败: \(error.localizedDescription)")
        }
    }

    // MARK: - Synchronous CLI Helper

    nonisolated static func checkSync(
        includePrerelease: Bool,
        proxyHost: String?,
        proxyPort: Int?
    ) -> Result<(current: String, release: UpdateReleaseInfo?, hasUpdate: Bool), Error> {
        let cur = currentVersion
        switch fetchLatestReleaseSync(includePrerelease: includePrerelease, proxyHost: proxyHost, proxyPort: proxyPort) {
        case .success(let rel):
            let hasNew = rel.map { isNewerVersion($0.version, than: cur) } ?? false
            return .success((cur, rel, hasNew))
        case .failure(let err):
            return .failure(err)
        }
    }

    nonisolated static func installSync(
        release: UpdateReleaseInfo,
        proxyHost: String?,
        proxyPort: Int?,
        restartAfterInstall: Bool
    ) -> Result<String, Error> {
        guard let asset = release.asset else {
            return .failure(updateError("Release \(release.tagName) 未包含 .zip 安装包"))
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ainetguard-cli-update-\(UUID().uuidString)", isDirectory: true)
        let zipURL = tempDir.appendingPathComponent(asset.name)
        defer {
            if !restartAfterInstall {
                try? FileManager.default.removeItem(at: tempDir)
            }
        }

        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let data = try fetchDataSyncWithProxyFallback(url: asset.downloadURL, proxyHost: proxyHost, proxyPort: proxyPort, timeout: 60)
            if let expectedSHA = asset.sha256Digest, !expectedSHA.isEmpty {
                let actualSHA = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard actualSHA.lowercased() == expectedSHA.lowercased() else {
                    return .failure(updateError("SHA-256 校验失败"))
                }
            }
            try data.write(to: zipURL, options: .atomic)

            let stagedApp: URL
            switch prepareStagedBundle(zipURL: zipURL, workDir: tempDir) {
            case .success(let app): stagedApp = app
            case .failure(let err): return .failure(err)
            }

            let targetApp = resolveTargetAppURL()
            let targetParent = targetApp.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: targetParent, withIntermediateDirectories: true)
            guard FileManager.default.isWritableFile(atPath: targetParent.path) else {
                return .failure(updateError("无权限写入 \(targetParent.path)"))
            }

            if restartAfterInstall {
                let runningPIDs = NSRunningApplication.runningApplications(withBundleIdentifier: "com.denszh.ainetguard")
                    .map(\.processIdentifier)
                for pid in runningPIDs where pid > 1 && pid != getpid() {
                    _ = Darwin.kill(pid, SIGTERM)
                }
                let waitPID = runningPIDs.first(where: { $0 != getpid() }) ?? 0
                try spawnSwapAndRelaunch(
                    stagedApp: stagedApp,
                    targetApp: targetApp,
                    cleanupDir: tempDir,
                    waitForPID: waitPID
                )
                return .success("已下载并启动升级至 \(release.tagName) → \(targetApp.path)")
            } else {
                try replaceBundleDirectly(stagedApp: stagedApp, targetApp: targetApp)
                return .success("已更新至 \(release.tagName) → \(targetApp.path)")
            }
        } catch {
            return .failure(error)
        }
    }

    // MARK: - SemVer & GitHub JSON Parsing (Pure & Testable)

    nonisolated static func isNewerVersion(_ candidate: String, than current: String) -> Bool {
        let a = parseSemVer(candidate)
        let b = parseSemVer(current)
        let maxLen = max(a.core.count, b.core.count)
        for idx in 0..<maxLen {
            let av = idx < a.core.count ? a.core[idx] : 0
            let bv = idx < b.core.count ? b.core[idx] : 0
            if av != bv { return av > bv }
        }
        switch (a.prerelease, b.prerelease) {
        case (nil, nil):
            return false
        case (nil, .some):
            return true // stable beats prerelease
        case (.some, nil):
            return false
        case let (.some(ap), .some(bp)):
            let aParts = ap.split(separator: ".").map(String.init)
            let bParts = bp.split(separator: ".").map(String.init)
            for i in 0..<min(aParts.count, bParts.count) {
                if aParts[i] == bParts[i] { continue }
                if let an = Int(aParts[i]), let bn = Int(bParts[i]) {
                    return an > bn
                }
                return aParts[i] > bParts[i]
            }
            return aParts.count > bParts.count
        }
    }

    private nonisolated static func parseSemVer(_ raw: String) -> (core: [Int], prerelease: String?) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        if let plusIdx = s.firstIndex(of: "+") {
            s = String(s[..<plusIdx])
        }
        let parts = s.split(separator: "-", maxSplits: 1).map(String.init)
        let core = parts[0].split(separator: ".").map { Int($0) ?? 0 }
        let pre = parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil
        return (core, pre)
    }

    nonisolated static func parseReleaseJSON(_ data: Data, includePrerelease: Bool) -> UpdateReleaseInfo? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }

        let candidates: [[String: Any]]
        if let single = json as? [String: Any] {
            candidates = [single]
        } else if let list = json as? [[String: Any]] {
            candidates = list
        } else {
            return nil
        }

        let isoFormatter = ISO8601DateFormatter()
        for item in candidates {
            if (item["draft"] as? Bool) == true { continue }
            let isPre = (item["prerelease"] as? Bool) ?? false
            if isPre && !includePrerelease { continue }
            guard let tagName = item["tag_name"] as? String, !tagName.isEmpty else { continue }

            let cleanVer = tagName.hasPrefix("v") || tagName.hasPrefix("V")
                ? String(tagName.dropFirst())
                : tagName
            let title = (item["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tagName
            let body = (item["body"] as? String) ?? ""
            let htmlStr = (item["html_url"] as? String) ?? "https://github.com/\(repoOwner)/\(repoName)/releases/tag/\(tagName)"
            let htmlURL = URL(string: htmlStr) ?? URL(string: "https://github.com/\(repoOwner)/\(repoName)/releases")!
            let publishedAt = (item["published_at"] as? String).flatMap { isoFormatter.date(from: $0) }

            let rawAssets = (item["assets"] as? [[String: Any]]) ?? []
            let zipAssets: [GitHubReleaseAsset] = rawAssets.compactMap { assetObj in
                guard let name = assetObj["name"] as? String,
                      name.lowercased().hasSuffix(".zip"),
                      let urlStr = assetObj["browser_download_url"] as? String,
                      let dlURL = URL(string: urlStr) else {
                    return nil
                }
                let size = (assetObj["size"] as? NSNumber)?.int64Value ?? 0
                let rawDigest = assetObj["digest"] as? String
                let sha: String? = rawDigest.map { d in
                    d.hasPrefix("sha256:") ? String(d.dropFirst("sha256:".count)) : d
                }
                return GitHubReleaseAsset(name: name, downloadURL: dlURL, size: size, sha256Digest: sha)
            }

            #if arch(arm64)
            let preferredArch = "arm64"
            #else
            let preferredArch = "x64"
            #endif
            let chosenAsset = zipAssets.first { $0.name.lowercased().contains(preferredArch) }
                ?? zipAssets.first { $0.name.lowercased().contains("universal") }
                ?? zipAssets.first { $0.name.lowercased().contains("macos") }
                ?? zipAssets.first

            return UpdateReleaseInfo(
                tagName: tagName,
                version: cleanVer,
                title: title,
                body: body,
                htmlURL: htmlURL,
                isPrerelease: isPre,
                publishedAt: publishedAt,
                asset: chosenAsset
            )
        }
        return nil
    }

    // MARK: - HTTP & Bundle Installation Helpers

    private nonisolated static func fetchLatestReleaseSync(
        includePrerelease: Bool,
        proxyHost: String?,
        proxyPort: Int?
    ) -> Result<UpdateReleaseInfo?, Error> {
        let endpoint = includePrerelease
            ? "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases?per_page=10"
            : "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases/latest"
        guard let url = URL(string: endpoint) else {
            return .failure(updateError("无效的更新检查地址"))
        }
        do {
            let data = try fetchDataSyncWithProxyFallback(url: url, proxyHost: proxyHost, proxyPort: proxyPort, timeout: 12)
            return .success(parseReleaseJSON(data, includePrerelease: includePrerelease))
        } catch {
            return .failure(error)
        }
    }

    private nonisolated static func makeSession(proxyHost: String?, proxyPort: Int?, timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = max(timeout, 120)
        if let host = proxyHost, !host.isEmpty, let port = proxyPort, port > 0 {
            config.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable as String: true,
                kCFNetworkProxiesHTTPProxy as String: host,
                kCFNetworkProxiesHTTPPort as String: port,
                kCFNetworkProxiesHTTPSEnable as String: true,
                kCFNetworkProxiesHTTPSProxy as String: host,
                kCFNetworkProxiesHTTPSPort as String: port
            ]
        }
        return URLSession(configuration: config)
    }

    private nonisolated static func makeRequest(url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue("AINetGuard/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        if url.host == "api.github.com" {
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        }
        return req
    }

    private nonisolated static func fetchDataSyncWithProxyFallback(
        url: URL,
        proxyHost: String?,
        proxyPort: Int?,
        timeout: TimeInterval
    ) throws -> Data {
        if let proxyHost, !proxyHost.isEmpty, let proxyPort, proxyPort > 0 {
            if let data = try? performSyncRequest(url: url, session: makeSession(proxyHost: proxyHost, proxyPort: proxyPort, timeout: timeout)) {
                return data
            }
        }
        return try performSyncRequest(url: url, session: makeSession(proxyHost: nil, proxyPort: nil, timeout: timeout))
    }

    private nonisolated static func performSyncRequest(url: URL, session: URLSession) throws -> Data {
        defer { session.finishTasksAndInvalidate() }
        let sem = DispatchSemaphore(value: 0)
        let box = SyncDataBox()
        let task = session.dataTask(with: makeRequest(url: url)) { data, response, error in
            if let error {
                box.error = error
            } else if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                box.error = updateError("GitHub 返回 HTTP \(http.statusCode)")
            } else if let data {
                box.data = data
            } else {
                box.error = updateError("空响应")
            }
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + 65) == .timedOut {
            task.cancel()
            throw updateError("网络请求超时")
        }
        if let err = box.error { throw err }
        return box.data ?? Data()
    }

    private func downloadBytesWithProgress(
        from url: URL,
        expectedBytes: Int64,
        proxyHost: String?,
        proxyPort: Int?,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> Data {
        if let proxyHost, !proxyHost.isEmpty, let proxyPort, proxyPort > 0 {
            do {
                return try await streamBytes(from: url, expectedBytes: expectedBytes, proxyHost: proxyHost, proxyPort: proxyPort, onProgress: onProgress)
            } catch {
                // Fall back to direct connection if proxy failed during download.
            }
        }
        return try await streamBytes(from: url, expectedBytes: expectedBytes, proxyHost: nil, proxyPort: nil, onProgress: onProgress)
    }

    private func streamBytes(
        from url: URL,
        expectedBytes: Int64,
        proxyHost: String?,
        proxyPort: Int?,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> Data {
        let session = Self.makeSession(proxyHost: proxyHost, proxyPort: proxyPort, timeout: 30)
        defer { session.finishTasksAndInvalidate() }

        let (asyncBytes, response) = try await session.bytes(for: Self.makeRequest(url: url))
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw Self.updateError("下载返回 HTTP \(http.statusCode)")
        }

        let total = max(expectedBytes, response.expectedContentLength)
        var buffer = Data()
        if total > 0 {
            buffer.reserveCapacity(Int(min(total, 32 * 1024 * 1024)))
        }
        var lastReported = 0.0
        for try await byte in asyncBytes {
            buffer.append(byte)
            if total > 0 {
                let frac = min(1.0, Double(buffer.count) / Double(total))
                if frac - lastReported >= 0.03 || frac >= 1.0 {
                    lastReported = frac
                    onProgress(frac)
                }
            }
        }
        onProgress(1.0)
        return buffer
    }

    nonisolated static func resolveTargetAppURL() -> URL {
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.bundleURL
        }
        let fm = FileManager.default
        let userApp = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/AINetGuard.app")
        if fm.fileExists(atPath: userApp.path) {
            return userApp
        }
        let sysApp = URL(fileURLWithPath: "/Applications/AINetGuard.app")
        if fm.fileExists(atPath: sysApp.path) {
            return sysApp
        }
        return userApp
    }

    private nonisolated static func prepareStagedBundle(zipURL: URL, workDir: URL) -> Result<URL, Error> {
        let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        } catch {
            return .failure(error)
        }

        let dittoOut = runCheckedTool("/usr/bin/ditto", args: ["-x", "-k", zipURL.path, extractDir.path], timeout: 30)
        guard dittoOut.code == 0 else {
            return .failure(updateError("解压更新包失败: \(dittoOut.output)"))
        }

        guard let appURL = findAppBundle(in: extractDir) else {
            return .failure(updateError("更新包内未找到 AINetGuard.app"))
        }

        let exeURL = appURL.appendingPathComponent("Contents/MacOS/AINetGuard")
        guard FileManager.default.isExecutableFile(atPath: exeURL.path) else {
            return .failure(updateError("新版本缺少可执行入口 AINetGuard"))
        }

        _ = runCheckedTool("/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", appURL.path], timeout: 10)
        let signCheck = runCheckedTool("/usr/bin/codesign", args: ["--verify", "--deep", "--strict", appURL.path], timeout: 15)
        if signCheck.code != 0 {
            _ = runCheckedTool("/usr/bin/codesign", args: ["--force", "--deep", "--sign", "-", appURL.path], timeout: 15)
        }
        return .success(appURL)
    }

    private nonisolated static func findAppBundle(in dir: URL) -> URL? {
        let fm = FileManager.default
        let direct = dir.appendingPathComponent("AINetGuard.app")
        if fm.fileExists(atPath: direct.path) {
            return direct
        }
        guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else { return nil }
        for case let url as URL in enumerator where url.pathExtension == "app" {
            return url
        }
        return nil
    }

    private nonisolated static func replaceBundleDirectly(stagedApp: URL, targetApp: URL) throws {
        let fm = FileManager.default
        let backupApp = targetApp.deletingPathExtension().appendingPathExtension("app.old-bak")
        try? fm.removeItem(at: backupApp)
        if fm.fileExists(atPath: targetApp.path) {
            try fm.moveItem(at: targetApp, to: backupApp)
        }
        do {
            try fm.moveItem(at: stagedApp, to: targetApp)
            try? fm.removeItem(at: backupApp)
            if fm.fileExists(atPath: AgentPromptBuilder.cliSymlinkURL.path) {
                let exePath = targetApp.appendingPathComponent("Contents/MacOS/AINetGuard").path
                try? fm.removeItem(at: AgentPromptBuilder.cliSymlinkURL)
                try? fm.createSymbolicLink(atPath: AgentPromptBuilder.cliSymlinkURL.path, withDestinationPath: exePath)
            }
        } catch {
            if fm.fileExists(atPath: backupApp.path), !fm.fileExists(atPath: targetApp.path) {
                try? fm.moveItem(at: backupApp, to: targetApp)
            }
            throw error
        }
    }

    private nonisolated static func spawnSwapAndRelaunch(
        stagedApp: URL,
        targetApp: URL,
        cleanupDir: URL,
        waitForPID: Int32
    ) throws {
        let scriptURL = cleanupDir.appendingPathComponent("apply-update.sh")
        let cliLink = AgentPromptBuilder.cliSymlinkURL.path
        let backupApp = targetApp.path + ".old-bak"
        let q = { (s: String) -> String in
            "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }

        let script = """
        #!/bin/sh
        OLD_PID=\(waitForPID)
        TARGET=\(q(targetApp.path))
        BACKUP=\(q(backupApp))
        STAGED=\(q(stagedApp.path))
        CLI_LINK=\(q(cliLink))
        CLEANUP=\(q(cleanupDir.path))

        i=0
        if [ "$OLD_PID" -gt 0 ]; then
          while kill -0 "$OLD_PID" 2>/dev/null && [ $i -lt 60 ]; do
            sleep 0.25
            i=$((i + 1))
          done
        fi

        rm -rf "$BACKUP"
        if [ -e "$TARGET" ]; then
          mv "$TARGET" "$BACKUP" || exit 1
        fi
        if mv "$STAGED" "$TARGET"; then
          rm -rf "$BACKUP"
          if [ -L "$CLI_LINK" ]; then
            ln -sfn "$TARGET/Contents/MacOS/AINetGuard" "$CLI_LINK"
          fi
          rm -rf "$CLEANUP"
          /usr/bin/open -n "$TARGET"
        else
          [ -e "$BACKUP" ] && mv "$BACKUP" "$TARGET"
          exit 1
        fi
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [scriptURL.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    private nonisolated static func runCheckedTool(_ path: String, args: [String], timeout: TimeInterval) -> (code: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        let timer = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private nonisolated static func updateError(_ message: String) -> NSError {
        NSError(domain: "AINetGuard.Update", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

private final class SyncDataBox: @unchecked Sendable {
    var data: Data?
    var error: Error?
}
