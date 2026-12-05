import Foundation

struct InstalledAppInfo: Identifiable, Hashable {
    var id: String { bundlePath }
    let name: String
    let bundlePath: String
}

enum ConfigStore {
    static let launchAgentLabel = "com.denszh.ainetguard"

    static var appSupportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("AINetGuard", isDirectory: true)
    }

    static var configURL: URL {
        appSupportDir.appendingPathComponent("config.json")
    }

    static func configModificationDate() -> Date? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: configURL.path)
        return attrs?[.modificationDate] as? Date
    }

    static var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    static let knownAICatalog: [MonitoredAppConfig] = [
        MonitoredAppConfig(
            id: "claude",
            name: "Claude",
            bundlePath: "/Applications/Claude.app",
            processPatterns: ["/Applications/Claude.app", "@anthropic-ai/claude-code", "claude"],
            enabled: true,
            isPriority: true,
            requireExplicitProxy: true,
            protectWithKillSwitch: true,
            freezeOnExitIPChange: true,
            iconSymbol: "sparkles",
            probeURL: "https://claude.ai/cdn-cgi/trace"
        ),
        MonitoredAppConfig(
            id: "antigravity",
            name: "Antigravity",
            bundlePath: "/Applications/Antigravity.app",
            processPatterns: ["/Applications/Antigravity.app", "language_server_macos"],
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            protectWithKillSwitch: false,
            iconSymbol: "atom",
            probeURL: "https://speed.cloudflare.com/cdn-cgi/trace"
        ),
        MonitoredAppConfig(
            id: "chatgpt",
            name: "ChatGPT",
            bundlePath: "/Applications/ChatGPT.app",
            processPatterns: ["/Applications/ChatGPT.app"],
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            protectWithKillSwitch: false,
            iconSymbol: "bubble.left.and.bubble.right",
            probeURL: "https://chatgpt.com/cdn-cgi/trace"
        ),
        MonitoredAppConfig(
            id: "codex",
            name: "Codex",
            bundlePath: "/Applications/Codex.app",
            processPatterns: ["/Applications/Codex.app", "SkyComputerUseService", "com.openai.sky.CUAService", "codex"],
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            protectWithKillSwitch: false,
            iconSymbol: "terminal",
            probeURL: "https://chatgpt.com/cdn-cgi/trace"
        ),
        MonitoredAppConfig(
            id: "cursor",
            name: "Cursor",
            bundlePath: "/Applications/Cursor.app",
            processPatterns: ["/Applications/Cursor.app"],
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            protectWithKillSwitch: false,
            iconSymbol: "cursorarrow.rays",
            probeURL: "https://www.cloudflare.com/cdn-cgi/trace"
        ),
        MonitoredAppConfig(
            id: "windsurf",
            name: "Windsurf",
            bundlePath: "/Applications/Windsurf.app",
            processPatterns: ["/Applications/Windsurf.app"],
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            protectWithKillSwitch: false,
            iconSymbol: "wind",
            probeURL: "https://1.1.1.1/cdn-cgi/trace"
        ),
        MonitoredAppConfig(
            id: "muse",
            name: "Muse",
            bundlePath: "/Applications/Muse.app",
            processPatterns: ["/Applications/Muse.app"],
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            protectWithKillSwitch: false,
            iconSymbol: "wand.and.stars",
            probeURL: "https://1.1.1.1/cdn-cgi/trace"
        ),
        MonitoredAppConfig(
            id: "grokbot",
            name: "Grok Bot",
            bundlePath: "/Applications/Grok Bot.app",
            processPatterns: ["/Applications/Grok Bot.app"],
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            protectWithKillSwitch: false,
            iconSymbol: "bolt.shield",
            probeURL: "https://grok.com/cdn-cgi/trace"
        ),
        MonitoredAppConfig(
            id: "perplexity",
            name: "Perplexity",
            bundlePath: "/Applications/Perplexity.app",
            processPatterns: ["/Applications/Perplexity.app"],
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            protectWithKillSwitch: false,
            iconSymbol: "magnifyingglass.circle",
            probeURL: "https://1.1.1.1/cdn-cgi/trace"
        ),
        MonitoredAppConfig(
            id: "poe",
            name: "Poe",
            bundlePath: "/Applications/Poe.app",
            processPatterns: ["/Applications/Poe.app"],
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            protectWithKillSwitch: false,
            iconSymbol: "ellipsis.bubble",
            probeURL: "https://1.1.1.1/cdn-cgi/trace"
        ),
        MonitoredAppConfig(
            id: "zed",
            name: "Zed",
            bundlePath: "/Applications/Zed.app",
            processPatterns: ["/Applications/Zed.app"],
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            protectWithKillSwitch: false,
            iconSymbol: "chevron.left.forwardslash.chevron.right",
            probeURL: "https://1.1.1.1/cdn-cgi/trace"
        ),
        MonitoredAppConfig(
            id: "codex-cli",
            name: "Codex CLI",
            bundlePath: nil,
            processPatterns: ["codex", "@openai/codex"],
            enabled: false,
            isPriority: false,
            requireExplicitProxy: false,
            protectWithKillSwitch: false,
            iconSymbol: "terminal",
            probeURL: "https://chatgpt.com/cdn-cgi/trace"
        ),
        MonitoredAppConfig(
            id: "gemini-cli",
            name: "Gemini CLI",
            bundlePath: nil,
            processPatterns: ["gemini", "@google/gemini-cli"],
            enabled: false,
            isPriority: false,
            requireExplicitProxy: false,
            protectWithKillSwitch: false,
            iconSymbol: "terminal",
            probeURL: "https://speed.cloudflare.com/cdn-cgi/trace"
        )
    ]

    static func defaultSettings() -> AppSettings {
        AppSettings(
            autoDetectProxy: true,
            proxyHost: "127.0.0.1",
            proxyPort: 1087,
            expectedExitIP: "",
            expectedExitCountry: "",
            refreshIntervalSeconds: 3.0,
            enableLeakNotifications: true,
            showSpeedInMenuBar: true,
            menuBarDisplayMode: .globeWithUpDown,
            killSwitchEnabled: false,
            killSwitchAction: .freezeSIGSTOP,
            autoResumeOnProxyRestore: true,
            themeMode: .darkGlass,
            monitoredApps: defaultApps()
        )
    }

    static func defaultApps() -> [MonitoredAppConfig] {
        let installedPaths = Set(scanInstalledApplications().map { $0.bundlePath.lowercased() })
        var selected: [MonitoredAppConfig] = []

        for var item in knownAICatalog {
            if let path = item.bundlePath {
                let userAppPath = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Applications")
                    .appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent)
                    .path
                if installedPaths.contains(path.lowercased()) {
                    selected.append(item)
                } else if installedPaths.contains(userAppPath.lowercased()) {
                    item.bundlePath = userAppPath
                    item.processPatterns.insert(userAppPath, at: 0)
                    selected.append(item)
                } else if item.id == "claude" {
                    selected.append(item)
                }
            }
        }
        return selected
    }

    static func load() -> AppSettings {
        guard FileManager.default.fileExists(atPath: configURL.path),
              let data = try? Data(contentsOf: configURL),
              var decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            let defaults = defaultSettings()
            save(defaults)
            return defaults
        }
        if decoded.monitoredApps.isEmpty {
            decoded.monitoredApps = defaultApps()
            save(decoded)
            return decoded
        }

        var migrated = false
        for i in decoded.monitoredApps.indices {
            let id = decoded.monitoredApps[i].id
            let name = decoded.monitoredApps[i].name
            let cur = decoded.monitoredApps[i].probeURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let targetDefault = MonitoredAppConfig.defaultProbeURL(for: id, appName: name)
            if (cur.isEmpty || cur == "https://1.1.1.1/cdn-cgi/trace") && targetDefault != "https://1.1.1.1/cdn-cgi/trace" {
                decoded.monitoredApps[i].probeURL = targetDefault
                migrated = true
            } else if id == "cursor" && (cur.isEmpty || cur == "https://cursor.com/cdn-cgi/trace") {
                decoded.monitoredApps[i].probeURL = targetDefault
                migrated = true
            }
        }
        if migrated {
            save(decoded)
        }
        return decoded
    }

    static func save(_ settings: AppSettings) {
        do {
            try FileManager.default.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(settings)
            try data.write(to: configURL, options: .atomic)
        } catch {
            fputs("AINetGuard ConfigStore save error: \(error)\n", stderr)
        }
    }

    static func scanInstalledApplications() -> [InstalledAppInfo] {
        let fm = FileManager.default
        let searchDirs = [
            URL(fileURLWithPath: "/Applications"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
            URL(fileURLWithPath: "/Applications/Setapp")
        ]
        var seen = Set<String>()
        var results: [InstalledAppInfo] = []

        func appendApp(at url: URL) {
            let path = url.path
            guard url.pathExtension == "app", !seen.contains(path) else { return }
            let name = url.deletingPathExtension().lastPathComponent
            if name == "AINetGuard" { return }
            seen.insert(path)
            results.append(InstalledAppInfo(name: name, bundlePath: path))
        }

        for dir in searchDirs {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
                continue
            }
            for item in items where item.pathExtension == "app" {
                appendApp(at: item)
            }
        }

        let safariURL = URL(fileURLWithPath: "/System/Applications/Safari.app")
        if fm.fileExists(atPath: safariURL.path) {
            appendApp(at: safariURL)
        }

        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func isLaunchAtLoginEnabled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    static func setLaunchAtLogin(_ enabled: Bool) {
        let fm = FileManager.default
        if !enabled {
            try? fm.removeItem(at: launchAgentURL)
            return
        }

        let defaultBundleExe = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/AINetGuard.app/Contents/MacOS/AINetGuard")
            .path
        let exePath: String
        if fm.isExecutableFile(atPath: defaultBundleExe) {
            exePath = defaultBundleExe
        } else {
            exePath = Bundle.main.executablePath ?? defaultBundleExe
        }

        let plist: [String: Any] = [
            "Label": launchAgentLabel,
            "ProgramArguments": [exePath],
            "RunAtLoad": true,
            "KeepAlive": false
        ]

        do {
            try fm.createDirectory(at: launchAgentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: launchAgentURL, options: .atomic)
        } catch {
            fputs("AINetGuard LaunchAgent write error: \(error)\n", stderr)
        }
    }

    static func toggleClaudeCLIProxyLock(enable: Bool, host: String, port: Int) -> Result<String, Error> {
        let fm = FileManager.default
        let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
        let settingsURL = dir.appendingPathComponent("settings.json")
        let backupURL = dir.appendingPathComponent("settings.json.bak")

        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var root: [String: Any] = [:]
            if fm.fileExists(atPath: settingsURL.path) {
                let raw = try Data(contentsOf: settingsURL)
                try? raw.write(to: backupURL, options: .atomic)
                if let obj = try JSONSerialization.jsonObject(with: raw) as? [String: Any] {
                    root = obj
                }
            }
            var env = (root["env"] as? [String: Any]) ?? [:]
            if enable {
                let proxyStr = "http://\(host):\(port)"
                env["HTTP_PROXY"] = proxyStr
                env["HTTPS_PROXY"] = proxyStr
                if (env["NO_PROXY"] as? String)?.isEmpty ?? true {
                    env["NO_PROXY"] = "localhost,127.0.0.1,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,198.18.0.0/15,100.64.0.0/10,.local"
                }
            } else {
                env.removeValue(forKey: "HTTP_PROXY")
                env.removeValue(forKey: "HTTPS_PROXY")
                env.removeValue(forKey: "http_proxy")
                env.removeValue(forKey: "https_proxy")
            }
            root["env"] = env
            let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
            try out.write(to: settingsURL, options: .atomic)
            return .success(enable ? "已将 Claude Code 死绑至 \(host):\(port)" : "已解除 Claude Code 代理死绑")
        } catch {
            return .failure(error)
        }
    }
}
