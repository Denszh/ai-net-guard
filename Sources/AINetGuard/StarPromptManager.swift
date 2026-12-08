import AppKit
import Foundation
import SwiftUI

enum StarPromptPolicy {
    static func shouldShow(
        launchCount: Int,
        firstLaunchAt: Date,
        now: Date,
        healthScore: Int,
        hasLeak: Bool,
        isStarred: Bool,
        isDismissedForever: Bool,
        snoozedUntil: Date?
    ) -> Bool {
        if isStarred || isDismissedForever || hasLeak {
            return false
        }
        if let snoozedUntil, snoozedUntil > now {
            return false
        }
        guard healthScore >= 80 else {
            return false
        }
        let elapsed = now.timeIntervalSince(firstLaunchAt)
        return launchCount >= 3 || elapsed >= 48 * 3600
    }
}

enum GitHubCLIStarrer {
    static let repoSlug = "Denszh/ai-net-guard"
    static let starArgs: [String] = [
        "api", "--hostname", "github.com", "--include", "--method", "PUT",
        "-H", "Accept: application/vnd.github+json",
        "/user/starred/\(repoSlug)"
    ]

    static func findGhExecutable(
        pathEnv: String? = ProcessInfo.processInfo.environment["PATH"],
        homeDir: String = NSHomeDirectory()
    ) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let pathEnv {
            for dir in pathEnv.split(separator: ":").map(String.init) where dir.hasPrefix("/") {
                let p = URL(fileURLWithPath: dir).appendingPathComponent("gh").path
                if !candidates.contains(p) {
                    candidates.append(p)
                }
            }
        }
        for dir in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "\(homeDir)/.local/bin"] {
            let p = "\(dir)/gh"
            if !candidates.contains(p) {
                candidates.append(p)
            }
        }
        return candidates.first(where: { fm.isExecutableFile(atPath: $0) })
    }

    static func isStarAccepted(stdout: String) -> Bool {
        let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.range(of: #"^HTTP/\d(?:\.\d)? 204\b"#, options: .regularExpression) != nil
    }

    static func starViaGH(
        proxyHost: String? = nil,
        proxyPort: Int? = nil,
        timeout: TimeInterval = 4.5
    ) -> Bool {
        guard let ghPath = findGhExecutable() else {
            return false
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ghPath)
        proc.arguments = starArgs
        proc.standardInput = FileHandle.nullDevice

        var env = ProcessInfo.processInfo.environment
        env["GH_PROMPT_DISABLED"] = "1"
        env["GH_NO_UPDATE_NOTIFIER"] = "1"
        env["NO_COLOR"] = "1"
        if let host = proxyHost?.trimmingCharacters(in: .whitespacesAndNewlines),
           !host.isEmpty,
           let port = proxyPort, port > 0 {
            let proxyURL = "http://\(host):\(port)"
            if (env["HTTPS_PROXY"] ?? env["https_proxy"] ?? "").isEmpty {
                env["HTTPS_PROXY"] = proxyURL
            }
            if (env["HTTP_PROXY"] ?? env["http_proxy"] ?? "").isEmpty {
                env["HTTP_PROXY"] = proxyURL
            }
        }
        proc.environment = env

        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            return false
        }

        var timedOut = false
        let killer = DispatchWorkItem {
            if proc.isRunning {
                timedOut = true
                proc.terminate()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        killer.cancel()

        guard !timedOut, proc.terminationStatus == 0 else {
            return false
        }
        let stdout = String(data: data, encoding: .utf8) ?? ""
        return isStarAccepted(stdout: stdout)
    }
}

@MainActor
final class StarPromptStore: ObservableObject {
    static let shared = StarPromptStore()

    private enum Keys {
        static let launchCount = "aiNetGuard.starPrompt.launchCount"
        static let firstLaunchAt = "aiNetGuard.starPrompt.firstLaunchAt"
        static let isStarred = "aiNetGuard.starPrompt.isStarred"
        static let isDismissedForever = "aiNetGuard.starPrompt.isDismissedForever"
        static let snoozedUntil = "aiNetGuard.starPrompt.snoozedUntil"
    }

    @Published private(set) var launchCount: Int
    @Published private(set) var firstLaunchAt: Date
    @Published private(set) var isStarred: Bool
    @Published private(set) var isDismissedForever: Bool
    @Published private(set) var snoozedUntil: Date?
    @Published private(set) var justStarred: Bool = false
    @Published private(set) var isStarring: Bool = false
    @Published private(set) var starredViaCLI: Bool = false

    private var recordedThisProcess = false
    private var thankYouResetTask: Task<Void, Never>?

    private init() {
        let d = UserDefaults.standard
        self.launchCount = d.integer(forKey: Keys.launchCount)
        if let ts = d.object(forKey: Keys.firstLaunchAt) as? Double, ts > 0 {
            self.firstLaunchAt = Date(timeIntervalSince1970: ts)
        } else {
            let now = Date()
            self.firstLaunchAt = now
            d.set(now.timeIntervalSince1970, forKey: Keys.firstLaunchAt)
        }
        self.isStarred = d.bool(forKey: Keys.isStarred)
        self.isDismissedForever = d.bool(forKey: Keys.isDismissedForever)
        if let snoozeTs = d.object(forKey: Keys.snoozedUntil) as? Double, snoozeTs > 0 {
            self.snoozedUntil = Date(timeIntervalSince1970: snoozeTs)
        } else {
            self.snoozedUntil = nil
        }
    }

    func recordLaunchIfNeeded() {
        guard !recordedThisProcess else { return }
        recordedThisProcess = true
        launchCount += 1
        UserDefaults.standard.set(launchCount, forKey: Keys.launchCount)
    }

    func shouldShow(healthScore: Int, hasLeak: Bool, now: Date = Date()) -> Bool {
        if isStarring || justStarred {
            return true
        }
        return StarPromptPolicy.shouldShow(
            launchCount: launchCount,
            firstLaunchAt: firstLaunchAt,
            now: now,
            healthScore: healthScore,
            hasLeak: hasLeak,
            isStarred: isStarred,
            isDismissedForever: isDismissedForever,
            snoozedUntil: snoozedUntil
        )
    }

    func markStarredAndOpenRepo() {
        guard !isStarred, !isStarring else { return }

        guard GitHubCLIStarrer.findGhExecutable() != nil else {
            completeStar(viaCLI: false, openBrowserFallback: true)
            return
        }

        isStarring = true
        let health = MonitorEngine.activeShared?.tunnelHealth
        let pHost: String? = (health?.proxyPortOpen == true) ? health?.detectedProxyHost : nil
        let pPort: Int? = (health?.proxyPortOpen == true) ? health?.detectedProxyPort : nil

        Task { [weak self] in
            let ok = await Task.detached(priority: .userInitiated) {
                GitHubCLIStarrer.starViaGH(proxyHost: pHost, proxyPort: pPort)
            }.value
            guard let self else { return }
            self.isStarring = false
            self.completeStar(viaCLI: ok, openBrowserFallback: !ok)
        }
    }

    private func completeStar(viaCLI: Bool, openBrowserFallback: Bool) {
        isStarred = true
        starredViaCLI = viaCLI
        justStarred = true
        UserDefaults.standard.set(true, forKey: Keys.isStarred)
        if openBrowserFallback {
            NSWorkspace.shared.open(UpdateManager.repoURL)
        }

        thankYouResetTask?.cancel()
        thankYouResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                self.justStarred = false
            }
        }
    }

    func snooze(days: Int = 14) {
        let target = Date().addingTimeInterval(Double(days) * 86400)
        snoozedUntil = target
        UserDefaults.standard.set(target.timeIntervalSince1970, forKey: Keys.snoozedUntil)
    }

    func dismissForever() {
        isDismissedForever = true
        UserDefaults.standard.set(true, forKey: Keys.isDismissedForever)
    }
}

struct StarPromptBannerCard: View {
    @Environment(\.appPalette) private var palette
    @ObservedObject private var starStore = StarPromptStore.shared
    var compact: Bool = true

    var body: some View {
        let isThankYou = starStore.justStarred
        let accentColor = isThankYou ? palette.safe : palette.warning

        HStack(spacing: compact ? 8 : 11) {
            ZStack {
                Circle()
                    .fill(accentColor.opacity(0.16))
                    .frame(width: compact ? 26 : 30, height: compact ? 26 : 30)
                Image(systemName: isThankYou ? "checkmark.seal.fill" : "star.fill")
                    .font(.system(size: compact ? 11.5 : 13, weight: .semibold))
                    .foregroundStyle(accentColor)
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text(
                    isThankYou
                        ? (starStore.starredViaCLI ? "已自动为你点亮 Star，感谢支持" : "感谢你的 Star 支持")
                        : "AI NetGuard 帮到你了吗？"
                )
                .font(.system(size: compact ? 11 : 12, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                Text(
                    isThankYou
                        ? "你的鼓励是 AI NetGuard 持续免费维护的动力"
                        : "开源免费维护，欢迎在 GitHub 点个 Star 支持持续更新"
                )
                .font(.system(size: compact ? 9.5 : 10.5))
                .foregroundStyle(palette.textSecondary)
                .lineLimit(2)
            }

            Spacer(minLength: 4)

            if !isThankYou {
                HStack(spacing: 5) {
                    Button {
                        starStore.markStarredAndOpenRepo()
                    } label: {
                        HStack(spacing: 4) {
                            if starStore.isStarring {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                            Text(starStore.isStarring ? "点亮中…" : "点个 Star")
                        }
                        .font(.system(size: compact ? 10 : 11, weight: .semibold))
                        .foregroundStyle(palette.isDark ? Color.black : Color.white)
                        .padding(.horizontal, compact ? 8 : 10)
                        .padding(.vertical, compact ? 4 : 5)
                        .background(palette.warning, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(starStore.isStarring)

                    Button {
                        starStore.snooze(days: 14)
                    } label: {
                        Text("稍后")
                            .font(.system(size: compact ? 10 : 10.5, weight: .medium))
                            .foregroundStyle(palette.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                    .disabled(starStore.isStarring)

                    Button {
                        starStore.dismissForever()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(palette.textMuted)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .disabled(starStore.isStarring)
                    .help("不再提示")
                }
            }
        }
        .padding(.horizontal, compact ? 10 : 12)
        .padding(.vertical, compact ? 8 : 10)
        .liquidGlassCard(accent: accentColor.opacity(0.6), tint: accentColor.opacity(0.05), cornerRadius: 11)
        .animation(.easeOut(duration: 0.2), value: isThankYou)
        .animation(.easeOut(duration: 0.2), value: starStore.isStarring)
    }
}
