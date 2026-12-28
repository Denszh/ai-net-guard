import AppKit
import CryptoKit
import Foundation
import UserNotifications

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
    nonisolated static let repoURL = URL(string: "https://github.com/\(repoOwner)/\(repoName)")!
    nonisolated static let releasesURL = URL(string: "https://github.com/\(repoOwner)/\(repoName)/releases")!

    enum UpdateState: Equatable {
        case idle
        case checking
        case upToDate(Date)
        case available(UpdateReleaseInfo)
        case downloading(Double, UpdateReleaseInfo)
        case readyToInstall(UpdateReleaseInfo)
        case installing(UpdateReleaseInfo)
        case error(String)
    }

    @Published private(set) var state: UpdateState = .idle
    @Published private(set) var availableUpdate: UpdateReleaseInfo? = nil
    @Published private(set) var recentReleases: [UpdateReleaseInfo] = []
    @Published private(set) var lastCheckedAt: Date? = nil

    private var backgroundTask: Task<Void, Never>?
    private weak var observedEngine: MonitorEngine?
    private var stagedBundle: (release: UpdateReleaseInfo, appURL: URL, workDir: URL)?
    private var isSilentlyStaging: Bool = false
    private var hasSpawnedSwap: Bool = false

    private static let notifiedStagedVersionKey = "aiNetGuard.notifiedStagedVersion"

    nonisolated static var stagingRootURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches", isDirectory: true)
        return caches.appendingPathComponent("AINetGuard/staged-update", isDirectory: true)
    }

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
                    if engine.settings.autoDownloadUpdates,
                       let rel = self.availableUpdate,
                       rel.asset != nil {
                        await self.stageUpdateSilently(
                            release: rel,
                            proxyHost: proxyHost,
                            proxyPort: proxyPort
                        )
                    }
                }
                try? await Task.sleep(nanoseconds: 6 * 3600 * 1_000_000_000)
            }
        }
    }

    func cleanupObsoleteStagedUpdates() {
        let fm = FileManager.default
        let root = Self.stagingRootURL
        guard let children = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
            return
        }
        let cur = Self.currentVersion
        for dir in children {
            let ver = dir.lastPathComponent
            if !Self.isNewerVersion(ver, than: cur) {
                try? fm.removeItem(at: dir)
                continue
            }
            if let appURL = Self.findAppBundle(in: dir) {
                let exeURL = appURL.appendingPathComponent("Contents/MacOS/AINetGuard")
                if fm.isExecutableFile(atPath: exeURL.path) {
                    let rel = UpdateReleaseInfo(
                        tagName: "v\(ver)",
                        version: ver,
                        title: "AI NetGuard v\(ver)",
                        body: "",
                        htmlURL: Self.releasesURL,
                        isPrerelease: ver.contains("-"),
                        publishedAt: nil,
                        asset: nil
                    )
                    stagedBundle = (rel, appURL, dir)
                    if availableUpdate == nil {
                        availableUpdate = rel
                    }
                    state = .readyToInstall(rel)
                }
            }
        }
    }

    func stageUpdateSilently(release: UpdateReleaseInfo, proxyHost: String?, proxyPort: Int?) async {
        guard Self.isBundleAvailable, !isSilentlyStaging else { return }
        guard let asset = release.asset else { return }
        let targetApp = Self.resolveTargetAppURL()
        let targetParent = targetApp.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: targetParent.path) else { return }

        if let staged = stagedBundle,
           staged.release.version == release.version,
           FileManager.default.fileExists(atPath: staged.appURL.path) {
            stagedBundle = (release, staged.appURL, staged.workDir)
            if case .available = state {
                state = .readyToInstall(release)
            }
            return
        }

        switch state {
        case .downloading, .installing:
            return
        default:
            break
        }

        isSilentlyStaging = true
        defer { isSilentlyStaging = false }

        let versionDir = Self.stagingRootURL.appendingPathComponent(release.version, isDirectory: true)
        let zipURL = versionDir.appendingPathComponent(asset.name)
        let fm = FileManager.default

        do {
            try? fm.removeItem(at: versionDir)
            try fm.createDirectory(at: versionDir, withIntermediateDirectories: true)

            let data = try await downloadBytesWithProgress(
                from: asset.downloadURL,
                expectedBytes: asset.size,
                proxyHost: proxyHost,
                proxyPort: proxyPort,
                onProgress: { _ in }
            )

            if let expectedSHA = asset.sha256Digest, !expectedSHA.isEmpty {
                let actualSHA = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard actualSHA.lowercased() == expectedSHA.lowercased() else {
                    try? fm.removeItem(at: versionDir)
                    return
                }
            }

            try data.write(to: zipURL, options: .atomic)
            let prepRes = await Task.detached(priority: .utility) { () -> Result<URL, Error> in
                Self.prepareStagedBundle(zipURL: zipURL, workDir: versionDir)
            }.value
            try? fm.removeItem(at: zipURL)

            guard case .success(let stagedApp) = prepRes else {
                try? fm.removeItem(at: versionDir)
                return
            }

            stagedBundle = (release, stagedApp, versionDir)
            state = .readyToInstall(release)
            notifyStagedUpdateReady(release: release)
        } catch {
            try? fm.removeItem(at: versionDir)
            if case .available = state {
                // Keep .available state silently without disturbing user
            }
        }
    }

    private func notifyStagedUpdateReady(release: UpdateReleaseInfo) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let defaults = UserDefaults.standard
        if defaults.string(forKey: Self.notifiedStagedVersionKey) == release.version {
            return
        }
        defaults.set(release.version, forKey: Self.notifiedStagedVersionKey)

        let content = UNMutableNotificationContent()
        content.title = "AI NetGuard 新版本已就绪"
        content.body = "v\(release.version) 已在后台下载校验完成，点击重启即可升级，或将在退出后自动生效。"
        content.sound = .default
        let req = UNNotificationRequest(identifier: "ainetguard-staged-\(release.version)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    func installStagedAndRelaunch() {
        guard !hasSpawnedSwap,
              let staged = stagedBundle,
              FileManager.default.fileExists(atPath: staged.appURL.path) else {
            return
        }
        let targetApp = Self.resolveTargetAppURL()
        let targetParent = targetApp.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: targetParent.path) else {
            NSWorkspace.shared.activateFileViewerSelecting([staged.appURL])
            state = .error("无权写入 \(targetParent.path)，已在 Finder 打开新版本包，请手动拖入替换")
            return
        }

        state = .installing(staged.release)
        do {
            hasSpawnedSwap = true
            try Self.spawnSwapAndRelaunch(
                stagedApp: staged.appURL,
                targetApp: targetApp,
                cleanupDir: staged.workDir,
                waitForPID: getpid(),
                relaunch: true
            )
            MonitorEngine.activeShared?.resumeAllFrozenApps()
            MonitorEngine.activeShared?.flushStats()
            NSApplication.shared.terminate(nil)
        } catch {
            hasSpawnedSwap = false
            state = .error("启动升级失败: \(error.localizedDescription)")
        }
    }

    func applyStagedUpdateOnQuitIfNeeded() {
        guard !hasSpawnedSwap,
              observedEngine?.settings.autoDownloadUpdates ?? true,
              let staged = stagedBundle,
              FileManager.default.fileExists(atPath: staged.appURL.path) else {
            return
        }
        let targetApp = Self.resolveTargetAppURL()
        let targetParent = targetApp.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: targetParent.path) else { return }

        hasSpawnedSwap = true
        try? Self.spawnSwapAndRelaunch(
            stagedApp: staged.appURL,
            targetApp: targetApp,
            cleanupDir: staged.workDir,
            waitForPID: getpid(),
            relaunch: false
        )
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

        let result = await Task.detached(priority: .utility) { () -> Result<[UpdateReleaseInfo], Error> in
            Self.fetchReleasesSync(includePrerelease: beta, proxyHost: pHost, proxyPort: pPort)
        }.value

        let now = Date()
        switch result {
        case .success(let releases):
            lastCheckedAt = now
            recentReleases = releases
            if let release = releases.first, Self.isNewerVersion(release.version, than: Self.currentVersion) {
                availableUpdate = release
                if let staged = stagedBundle,
                   staged.release.version == release.version,
                   FileManager.default.fileExists(atPath: staged.appURL.path) {
                    stagedBundle = (release, staged.appURL, staged.workDir)
                    state = .readyToInstall(release)
                } else {
                    state = .available(release)
                }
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
        guard let release = availableUpdate else {
            state = .error("当前版本未找到可下载的 macOS 安装包")
            return
        }
        if let staged = stagedBundle,
           staged.release.version == release.version,
           FileManager.default.fileExists(atPath: staged.appURL.path) {
            installStagedAndRelaunch()
            return
        }
        guard let asset = release.asset else {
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

            hasSpawnedSwap = true
            try Self.spawnSwapAndRelaunch(
                stagedApp: stagedApp,
                targetApp: targetApp,
                cleanupDir: tempDir,
                waitForPID: getpid(),
                relaunch: true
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
        parseReleaseListJSON(data, includePrerelease: includePrerelease).first
    }

    nonisolated static func parseReleaseListJSON(_ data: Data, includePrerelease: Bool) -> [UpdateReleaseInfo] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        let candidates: [[String: Any]]
        if let single = json as? [String: Any] {
            candidates = [single]
        } else if let list = json as? [[String: Any]] {
            candidates = list
        } else {
            return []
        }

        let isoFormatter = ISO8601DateFormatter()
        var out: [UpdateReleaseInfo] = []
        for item in candidates {
            if (item["draft"] as? Bool) == true { continue }
            let isPre = (item["prerelease"] as? Bool) ?? false
            if isPre && !includePrerelease { continue }
            guard let tagName = item["tag_name"] as? String, !tagName.isEmpty else { continue }

            let cleanVer = normalizeVersionString(tagName)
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

            out.append(UpdateReleaseInfo(
                tagName: tagName,
                version: cleanVer,
                title: title,
                body: body,
                htmlURL: htmlURL,
                isPrerelease: isPre,
                publishedAt: publishedAt,
                asset: chosenAsset
            ))
        }
        return out
    }

    // MARK: - User-Readable Changelog Aggregation & Parsing

    var changelogSummary: UpdateChangelogSummary {
        changelogSummary(includeHistory: false)
    }

    func changelogSummary(includeHistory: Bool) -> UpdateChangelogSummary {
        Self.buildChangelogSummary(
            currentVersion: Self.currentVersion,
            releases: recentReleases,
            targetRelease: availableUpdate,
            includeHistory: includeHistory
        )
    }

    private nonisolated static func normalizeVersionString(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        if let dashIdx = s.firstIndex(of: "-"), s[dashIdx...] == "-win" {
            s = String(s[..<dashIdx])
        }
        return s
    }

    private nonisolated static let curatedChineseNotes: [String: [(UpdateChangelogCategory, String)]] = [
        "1.3.23": [
            (.fix, "修复部分应用在运行中仍显示「空闲」或「未运行」的问题。"),
            (.fix, "修复开启 BetterDisplay 滤镜时点击弹窗外部无法自动收起的问题。")
        ],
        "1.3.21": [
            (.feature, "可以在应用内切换界面语言。")
        ],
        "1.3.20": [
            (.feature, "界面跟随系统语言切换英文。")
        ],
        "1.3.19": [
            (.fix, "连接多时，新连接不再卡住。"),
            (.improvement, "可以给现有规则补上 no-resolve，减少 DNS 泄露。")
        ],
        "1.3.18": [
            (.improvement, "大幅降低后台驻留 CPU 与能耗占用：将系统代理、网卡、进程与连接采集全面升级为 macOS 原生内核 API，替代高频外部命令行轮询。"),
            (.improvement, "面板与大看板隐藏时自动暂停后台动画与冗余重绘，状态栏地球图标改由轻量原生定时切换，空闲 CPU 占用降至约 1% 以内。"),
            (.improvement, "无监控应用运行或界面隐藏时自动按需节流流量采样，网络切换或系统唤醒时即时刷新缓存。")
        ],
        "1.3.17": [
            (.fix, "修复「AI 会话统计」在较大的 Claude / Codex 会话记录下持续占用 CPU、内存升高的问题。"),
            (.improvement, "优化会话统计的刷新方式：只处理新增内容，记录未变化时不再重复读取；刷新间隔调整为 60 秒。")
        ],
        "1.3.16": [
            (.feature, "主界面支持悬停边框与底角拖拽缩放并记忆窗口尺寸（双击边框可一键复位），同时锁定最小尺寸保证界面完整显示。"),
            (.feature, "流量统计新增时间范围选择，支持今日 / 近 7 天 / 近 30 天与自定义起止日期（含昨日、近 14 天、本月、近 90 天快捷筛选），统计记录保留周期扩展至 90 天。"),
            (.improvement, "全面重构窗口与 Tab 切换动效及规则页交互：修复所有标签页与设置布局切换抖动、优化全客户端标签换行与实时代理策略下拉选择，并让安全演练卡片居中展示且点击后自动收起。"),
            (.fix, "修复配置向导验证通过后返回主界面短暂误报环境异常、设置页左下角版本号裁切，以及原生背后混合玻璃材质在 0% 极透度与截图下的通透还原问题。")
        ],
        "1.3.15": [
            (.feature, "新增 5 步图形化首次配置向导，支持客户端识别、住宅 IP 配置、应用挑选与实时网络复检；同步上线 macOS / Windows 一键终端安装脚本。"),
            (.improvement, "优化 DNS 防泄露双路径检测与分流建议，避免影响国内网站与企业内网；住宅 IP 节点生成器默认直连，按需勾选前置中转并自动适配客户端格式。"),
            (.improvement, "精简主面板顶部与底部布局、重排设置侧栏分组，反馈弹窗精简为「Bug 反馈 / 功能建议」，支持一键点亮 GitHub Star 并在点亮后自动隐藏入口。"),
            (.fix, "修复未监控 Claude 时安全体检评分无法达到 100 分的问题，以及切换监控应用瞬间残留旧采样引发的直连误报。")
        ],
        "1.3.14": [
            (.feature, "安全体检新增「DNS 防泄露」环境建议，检测国内 DNS 解析出口并提供一键整改指引（不扣核心评分）。"),
            (.feature, "安全体检新增「时区一致性」环境建议，按 UTC 偏移比对本地与出口地区时区并提供快捷设置入口。"),
            (.improvement, "点击「重新体检」时自动同步刷新出口节点、DNS 与时区状态。")
        ],
        "1.3.13": [
            (.feature, "区分展示「部分 TUN」与「仅 TUN」状态，展开应用即可查看已验证显式代理与仍走 TUN 的真实进程名，并为原生辅助组件提供兼容说明与一键「允许 TUN 兜底」。"),
            (.feature, "安全闸门代理升级为 HTTP CONNECT 与 SOCKS5 混合监听入口，同时支持端口回环冲突检测与 TUN 共存提示。"),
            (.fix, "修复含空格路径或长名称辅助进程被截断的问题，并新增 Codex 桌面端与辅助服务内置识别。")
        ],
        "1.3.12": [
            (.feature, "新增「每次新建连接实时核验 (0 缓存)」模式，防止代理商后台秒换 IP 漏检，并支持一键经安全闸门重启 Claude 桌面版。"),
            (.feature, "macOS 正式接入 Apple Developer ID 签名与公证，下载后可直接双击打开；打开即自动弹出面板并防止重复多开。"),
            (.improvement, "新增 Crown (`crown-cli`) 代理识别与体检指引，设置中新增「关于」、更新清单与脱敏问题反馈入口。")
        ],
        "1.3.11": [
            (.feature, "新增「安全闸门代理」，节点换 IP 时提前拦截新请求并断开旧连接，防止漏连。"),
            (.feature, "原生支持纯 TUN 代理模式（如 Surflare、WireGuard），无需再手动开启本地代理端口。"),
            (.improvement, "安全闸门支持一键「演练跳 IP 拦截」自检与「退出时保持拦截」防漏开关。")
        ],
        "1.3.10": [
            (.feature, "支持在软件内直接「换节点 / 改道」，不用切去代理软件反复改配置。"),
            (.improvement, "Shadowrocket 分流改用单应用独立模块，不改动主配置文件，随时可一键关闭。"),
            (.improvement, "关闭应用监控时自动提醒残留分流规则，避免断网或走错节点。")
        ],
        "1.3.9": [
            (.feature, "新增静态住宅 IP 一键生成配置，以及新手 3 步快速上手向导。"),
            (.fix, "修复部分代理客户端状态识别不准与健康体检误报问题。")
        ]
    ]

    nonisolated static func isUserFacingChineseChangelog(_ body: String) -> Bool {
        if body.contains("### 新功能") || body.contains("### 改进") || body.contains("### 修复") {
            return true
        }
        var total = 0
        var cjk = 0
        for scalar in body.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
            total += 1
            if (0x4E00...0x9FFF).contains(scalar.value) {
                cjk += 1
            }
        }
        guard total > 0 else { return false }
        return Double(cjk) / Double(total) >= 0.35
    }

    nonisolated static func parseMarkdownChangelog(body: String, version: String) -> [(UpdateChangelogCategory, String)] {
        let lines = body.components(separatedBy: .newlines)
        var currentCategory: UpdateChangelogCategory? = nil
        var skipOtherPlatform = false
        var items: [(UpdateChangelogCategory, String)] = []

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            let lower = trimmed.lowercased()
            if lower.contains("full changelog") || lower.hasPrefix("https://") || lower.hasPrefix("http://") {
                continue
            }

            if trimmed.hasPrefix("#") {
                let heading = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased()
                if heading == "windows" || heading.hasPrefix("windows ") {
                    skipOtherPlatform = true
                    continue
                } else {
                    skipOtherPlatform = false
                }
                if heading.contains("新功能") || heading.contains("feature") || heading.contains("added") {
                    currentCategory = .feature
                } else if heading.contains("修复") || heading.contains("fix") || heading.contains("bug") {
                    currentCategory = .fix
                } else if heading.contains("改进") || heading.contains("优化") || heading.contains("improv") || heading.contains("enhanc") || heading.contains("chang") {
                    currentCategory = .improvement
                } else if heading == "macos" || heading == "cross-platform" {
                    currentCategory = nil
                }
                continue
            }

            if skipOtherPlatform { continue }

            guard trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") else { continue }
            var text = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }

            // Clean **Title**: Description -> Title：Description
            if text.hasPrefix("**") {
                if let closeRange = text.range(of: "**", range: text.index(text.startIndex, offsetBy: 2)..<text.endIndex) {
                    let boldPart = String(text[text.index(text.startIndex, offsetBy: 2)..<closeRange.lowerBound])
                    var rest = String(text[closeRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if rest.hasPrefix(":") || rest.hasPrefix("：") {
                        rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                        text = rest.isEmpty ? boldPart : "\(boldPart)：\(rest)"
                    } else {
                        text = boldPart + (rest.isEmpty ? "" : " \(rest)")
                    }
                }
            }
            text = text.replacingOccurrences(of: "**", with: "")

            let cat: UpdateChangelogCategory
            if let explicit = currentCategory {
                cat = explicit
            } else {
                let tLow = text.lowercased()
                if tLow.contains("修复") || tLow.contains("fix") || tLow.contains("bug") || tLow.contains("解决") {
                    cat = .fix
                } else if tLow.contains("新增") || tLow.contains("支持") || tLow.hasPrefix("add") || tLow.contains("new ") || tLow.contains("support") {
                    cat = .feature
                } else {
                    cat = .improvement
                }
            }
            items.append((cat, text))
        }
        return items
    }

    nonisolated static func buildChangelogSummary(
        currentVersion: String,
        releases: [UpdateReleaseInfo],
        targetRelease: UpdateReleaseInfo?,
        includeHistory: Bool = false
    ) -> UpdateChangelogSummary {
        let curVer = normalizeVersionString(currentVersion)
        let sortedAll = releases.sorted { isNewerVersion($0.version, than: $1.version) }

        var selected: [UpdateReleaseInfo] = []
        let hasUpdate = targetRelease.map { isNewerVersion($0.version, than: curVer) } ?? false

        if hasUpdate, let target = targetRelease {
            selected = sortedAll.filter { rel in
                isNewerVersion(rel.version, than: curVer) && !isNewerVersion(rel.version, than: target.version)
            }
            if !selected.contains(where: { normalizeVersionString($0.version) == normalizeVersionString(target.version) }) {
                selected.insert(target, at: 0)
            }
        } else if !sortedAll.isEmpty {
            let count = includeHistory ? 3 : 1
            selected = Array(sortedAll.prefix(count))
        } else {
            let curatedKeys = curatedChineseNotes.keys.sorted { isNewerVersion($0, than: $1) }
            let count = includeHistory ? 3 : 1
            selected = curatedKeys.prefix(count).map { ver in
                UpdateReleaseInfo(
                    tagName: "v\(ver)",
                    version: ver,
                    title: "AI NetGuard v\(ver)",
                    body: "",
                    htmlURL: releasesURL,
                    isPrerelease: false,
                    publishedAt: nil,
                    asset: nil
                )
            }
        }

        var flatItems: [UpdateChangelogItem] = []
        var idx = 0
        for rel in selected {
            let ver = normalizeVersionString(rel.version)
            let parsed = parseMarkdownChangelog(body: rel.body, version: ver)
            let resolvedPairs: [(UpdateChangelogCategory, String)]
            if isUserFacingChineseChangelog(rel.body) && !parsed.isEmpty {
                resolvedPairs = parsed
            } else if let curated = curatedChineseNotes[ver] {
                resolvedPairs = curated
            } else if !parsed.isEmpty {
                resolvedPairs = parsed
            } else {
                resolvedPairs = [(.improvement, "版本 v\(ver) 常规优化与稳定性提升")]
            }

            for (cat, text) in resolvedPairs {
                flatItems.append(UpdateChangelogItem(
                    id: "\(ver)-\(idx)",
                    category: cat,
                    text: text,
                    version: ver
                ))
                idx += 1
            }
        }

        let toVer = normalizeVersionString(targetRelease?.version ?? selected.first?.version ?? curVer)
        let rangeText: String
        if selected.count >= 2, let newest = selected.first, let oldest = selected.last {
            rangeText = "v\(normalizeVersionString(oldest.version)) – v\(normalizeVersionString(newest.version))"
        } else {
            rangeText = "v\(toVer)"
        }

        return UpdateChangelogSummary(
            fromVersion: curVer,
            toVersion: toVer,
            versionCount: max(selected.count, 1),
            versionRangeText: rangeText,
            items: flatItems
        )
    }

    // MARK: - HTTP & Bundle Installation Helpers

    private nonisolated static func fetchLatestReleaseSync(
        includePrerelease: Bool,
        proxyHost: String?,
        proxyPort: Int?
    ) -> Result<UpdateReleaseInfo?, Error> {
        switch fetchReleasesSync(includePrerelease: includePrerelease, proxyHost: proxyHost, proxyPort: proxyPort) {
        case .success(let list):
            return .success(list.first)
        case .failure(let err):
            return .failure(err)
        }
    }

    nonisolated static func parseReleaseFromRedirectLocation(
        _ location: String,
        webBase: String = "https://github.com"
    ) -> UpdateReleaseInfo? {
        var cleanLoc = location.trimmingCharacters(in: .whitespacesAndNewlines)
        if let qIdx = cleanLoc.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            cleanLoc = String(cleanLoc[..<qIdx])
        }
        let marker = "/releases/tag/"
        guard let markerRange = cleanLoc.range(of: marker) else {
            return nil
        }
        let tag = String(cleanLoc[markerRange.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let ver = normalizeVersionString(tag)
        guard !tag.isEmpty, !ver.isEmpty else {
            return nil
        }
        #if arch(arm64)
        let archSlug = "arm64"
        #else
        let archSlug = "x64"
        #endif
        let assetName = "AINetGuard-v\(ver)-macos-\(archSlug).zip"
        let base = webBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let dlURL = URL(string: "\(base)/\(repoOwner)/\(repoName)/releases/download/\(tag)/\(assetName)")
        let htmlURL = URL(string: "\(base)/\(repoOwner)/\(repoName)/releases/tag/\(tag)") ?? releasesURL
        return UpdateReleaseInfo(
            tagName: tag,
            version: ver,
            title: tag,
            body: "",
            htmlURL: htmlURL,
            isPrerelease: ver.contains("-"),
            publishedAt: nil,
            asset: dlURL.map {
                GitHubReleaseAsset(name: assetName, downloadURL: $0, size: 0, sha256Digest: nil)
            }
        )
    }

    nonisolated static func fetchReleasesSync(
        includePrerelease: Bool,
        proxyHost: String?,
        proxyPort: Int?,
        apiBase: String = "https://api.github.com",
        webBase: String = "https://github.com"
    ) -> Result<[UpdateReleaseInfo], Error> {
        let cleanAPIBase = apiBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var lastError: Error?

        let listEndpoint = "\(cleanAPIBase)/repos/\(repoOwner)/\(repoName)/releases?per_page=15"
        if let listURL = URL(string: listEndpoint) {
            do {
                let listData = try fetchDataSyncWithProxyFallback(url: listURL, proxyHost: proxyHost, proxyPort: proxyPort, timeout: 12)
                let parsed = parseReleaseListJSON(listData, includePrerelease: includePrerelease)
                if !parsed.isEmpty {
                    return .success(parsed)
                }
            } catch {
                lastError = error
            }
        }

        if !includePrerelease,
           let latestURL = URL(string: "\(cleanAPIBase)/repos/\(repoOwner)/\(repoName)/releases/latest") {
            do {
                let data = try fetchDataSyncWithProxyFallback(url: latestURL, proxyHost: proxyHost, proxyPort: proxyPort, timeout: 12)
                let parsed = parseReleaseListJSON(data, includePrerelease: false)
                if !parsed.isEmpty {
                    return .success(parsed)
                }
            } catch {
                lastError = error
            }
        }

        if let webRel = fetchLatestReleaseViaWebRedirectSync(proxyHost: proxyHost, proxyPort: proxyPort, webBase: webBase) {
            return .success([webRel])
        }

        return .failure(lastError ?? updateError("无法获取 GitHub Releases 列表"))
    }

    private nonisolated static func fetchLatestReleaseViaWebRedirectSync(
        proxyHost: String?,
        proxyPort: Int?,
        webBase: String = "https://github.com"
    ) -> UpdateReleaseInfo? {
        let cleanWebBase = webBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(cleanWebBase)/\(repoOwner)/\(repoName)/releases/latest") else {
            return nil
        }
        if let proxyHost, !proxyHost.isEmpty, let proxyPort, proxyPort > 0 {
            if let loc = try? performSyncRedirectLocation(url: url, session: makeRedirectSession(proxyHost: proxyHost, proxyPort: proxyPort, timeout: 12)),
               let rel = parseReleaseFromRedirectLocation(loc, webBase: cleanWebBase) {
                return rel
            }
        }
        if let loc = try? performSyncRedirectLocation(url: url, session: makeRedirectSession(proxyHost: nil, proxyPort: nil, timeout: 12)),
           let rel = parseReleaseFromRedirectLocation(loc, webBase: cleanWebBase) {
            return rel
        }
        return nil
    }

    private nonisolated static func makeRedirectSession(proxyHost: String?, proxyPort: Int?, timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = max(timeout, 30)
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
        return URLSession(configuration: config, delegate: RedirectBlockerDelegate(), delegateQueue: nil)
    }

    private nonisolated static func performSyncRedirectLocation(url: URL, session: URLSession) throws -> String {
        defer { session.finishTasksAndInvalidate() }
        let sem = DispatchSemaphore(value: 0)
        let box = SyncDataBox()
        var req = URLRequest(url: url)
        req.setValue("AINetGuard/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let task = session.dataTask(with: req) { _, response, error in
            if let error {
                box.error = error
            } else if let http = response as? HTTPURLResponse {
                if (300...399).contains(http.statusCode),
                   let loc = http.value(forHTTPHeaderField: "Location"),
                   !loc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    box.data = Data(loc.utf8)
                } else {
                    box.error = updateError("GitHub 页面跳转状态异常: HTTP \(http.statusCode)")
                }
            } else {
                box.error = updateError("空响应")
            }
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + 20) == .timedOut {
            task.cancel()
            throw updateError("网络请求超时")
        }
        if let err = box.error { throw err }
        return String(data: box.data ?? Data(), encoding: .utf8) ?? ""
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
        waitForPID: Int32,
        relaunch: Bool = true
    ) throws {
        let scriptURL = cleanupDir.appendingPathComponent("apply-update.sh")
        let cliLink = AgentPromptBuilder.cliSymlinkURL.path
        let backupApp = targetApp.path + ".old-bak"
        let q = { (s: String) -> String in
            "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let relaunchLine = relaunch ? "/usr/bin/open -n \"$TARGET\"" : ""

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
          \(relaunchLine)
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

private final class RedirectBlockerDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private final class SyncDataBox: @unchecked Sendable {
    var data: Data?
    var error: Error?
}

enum FeedbackKind: String, CaseIterable, Identifiable, Sendable {
    case bug = "Bug 反馈"
    case feature = "功能建议"

    var id: String { rawValue }

    var titlePrefix: String {
        switch self {
        case .bug: return "[Bug] "
        case .feature: return "[Feature] "
        }
    }

    var labels: String {
        switch self {
        case .bug: return "bug,auto-triage"
        case .feature: return "enhancement,auto-triage"
        }
    }
}

enum IssueFeedbackBuilder {
    nonisolated static let newIssueBaseURL = "https://github.com/\(UpdateManager.repoOwner)/\(UpdateManager.repoName)/issues/new"

    nonisolated static func redactIPs(_ text: String) -> String {
        var out = text
        if let v4Regex = try? NSRegularExpression(pattern: #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#) {
            out = v4Regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "<IP>")
        }
        if let v6Regex = try? NSRegularExpression(pattern: #"\b[0-9a-fA-F:]{2,}:[0-9a-fA-F:]{2,}\b"#) {
            out = v6Regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "<IPv6>")
        }
        return out
    }

    @MainActor
    static func buildSanitizedDiagnostics(engine: MonitorEngine) -> String {
        let h = engine.tunnelHealth
        let gp = engine.guardProxyStatus
        let s = engine.settings
        let isPureTun = !h.proxyPortOpen && h.shadowrocketTunnelUp
        let tunNames = h.activeTunnels.map(\.interface).joined(separator: ", ")
        #if arch(arm64)
        let archName = "arm64"
        #else
        let archName = "x86_64"
        #endif

        let failedItems = (engine.healthReport?.items ?? [])
            .filter { !$0.passed }
            .map { "\($0.id)(\($0.title))" }
        let auditFailedDesc = failedItems.isEmpty ? "none" : failedItems.joined(separator: ", ")
        let exitCountry = engine.claudeProbe?.country ?? engine.generalProbe?.country ?? "unknown"
        let hasLock = !s.expectedExitIP.isEmpty || !s.expectedExitCountry.isEmpty
        let recentAlerts = engine.alerts.prefix(3).map { alert -> String in
            "- [\(alert.severity)] \(alert.appName): \(redactIPs(alert.message))"
        }

        var lines: [String] = [
            "- **App**: AI NetGuard v\(UpdateManager.currentVersion) (macOS \(archName))",
            "- **OS**: \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "- **Proxy Mode**: app=\(h.detectedProxyAppName ?? "none"), proxyPortOpen=\(h.proxyPortOpen), port=\(h.detectedProxyPort), tunUp=\(h.shadowrocketTunnelUp) [\(tunNames.isEmpty ? "none" : tunNames)], pureTUN=\(isPureTun)",
            "- **Guard Proxy**: running=\(gp.running), claudeBound=\(h.claudeBoundToGuardProxy), failClosedOnQuit=\(s.guardProxyFailClosedOnQuit)",
            "- **Kill Switch**: enabled=\(s.killSwitchEnabled), paused=\(engine.isKillSwitchPaused), action=\(s.killSwitchAction.rawValue)",
            "- **Health Audit**: \(engine.healthReport?.score ?? 0)/100, failed=[\(auditFailedDesc)]",
            "- **Exit Geo**: country=\(exitCountry), baselineLocked=\(hasLock)"
        ]
        if !recentAlerts.isEmpty {
            lines.append("- **Recent Alerts (sanitized)**:")
            lines.append(contentsOf: recentAlerts)
        }
        return lines.joined(separator: "\n")
    }

    nonisolated static func buildIssueURL(
        kind: FeedbackKind,
        title: String,
        detail: String,
        diagnostics: String?,
        contactEmail: String? = nil
    ) -> URL {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullTitle = trimmedTitle.isEmpty
            ? "\(kind.titlePrefix)用户反馈问题"
            : (trimmedTitle.hasPrefix("[") ? trimmedTitle : "\(kind.titlePrefix)\(trimmedTitle)")

        let detailText = redactIPs(detail.trimmingCharacters(in: .whitespacesAndNewlines))
        var sections: [String] = [
            "## 问题描述\n\(detailText.isEmpty ? "（请补充具体现象与复现步骤）" : detailText)",
            "## 复现步骤 / 期望行为\n1. \n2. "
        ]
        let cleanEmail = (contactEmail ?? "")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanEmail.isEmpty {
            sections.append("## 联系邮箱\n\(cleanEmail)")
        }
        if let diag = diagnostics?.trimmingCharacters(in: .whitespacesAndNewlines), !diag.isEmpty {
            sections.append("## 环境信息（已脱敏）\n\(redactIPs(diag))")
        }
        var body = sections.joined(separator: "\n\n")
        if body.count > 3200 {
            body = String(body.prefix(3180)) + "\n\n...(truncated)"
        }

        var comps = URLComponents(string: newIssueBaseURL)!
        comps.queryItems = [
            URLQueryItem(name: "title", value: fullTitle),
            URLQueryItem(name: "labels", value: kind.labels),
            URLQueryItem(name: "body", value: body)
        ]
        return comps.url ?? URL(string: newIssueBaseURL)!
    }
}
