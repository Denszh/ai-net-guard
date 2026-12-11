import Foundation
import SwiftUI

enum MenuBarDisplayMode: String, Codable, CaseIterable, Identifiable {
    case protectedGlobe
    case spinningGlobe
    case globeWithUpDown
    case globeWithCountry
    case spinningGlobeWithSpeed

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .protectedGlobe: return "仅受保护地球图标（极简）"
        case .spinningGlobe: return "转动的地球图标"
        case .globeWithUpDown: return "地球 + 实时上下行（↑/↓）"
        case .globeWithCountry: return "地球 + 出口地区"
        case .spinningGlobeWithSpeed: return "转动地球 + 地区与下行"
        }
    }

    var isAnimated: Bool {
        self == .spinningGlobe || self == .spinningGlobeWithSpeed
    }

    var showsSpeed: Bool {
        self == .globeWithUpDown || self == .spinningGlobeWithSpeed
    }
}

enum SettingsLayoutStyle: String, Codable, CaseIterable, Identifiable {
    case sidebar
    case singleColumn

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .sidebar: return "左侧分栏"
        case .singleColumn: return "单栏列表"
        }
    }
}

enum RouteKind: String, Codable, CaseIterable, Hashable {
    case proxyLock
    case shadowrocketTUN
    case aTrust
    case tailscale
    case localIPC
    case directLeak
    case unknown

    var displayName: String {
        switch self {
        case .proxyLock: return "代理锁死"
        case .shadowrocketTUN: return "VPN 隧道"
        case .aTrust: return "内网 / 企业VPN"
        case .tailscale: return "Mesh / TS"
        case .localIPC: return "本地通信"
        case .directLeak: return "直连泄漏!"
        case .unknown: return "未知"
        }
    }

    var shortLabel: String {
        switch self {
        case .proxyLock: return "代理锁死"
        case .shadowrocketTUN: return "VPN TUN"
        case .aTrust: return "内网"
        case .tailscale: return "Mesh"
        case .localIPC: return "本地 IPC"
        case .directLeak: return "直连泄漏!"
        case .unknown: return "未知"
        }
    }

    var color: Color {
        AppPalette.dark.color(for: self)
    }

    var priorityRank: Int {
        switch self {
        case .directLeak: return 100
        case .proxyLock: return 80
        case .shadowrocketTUN: return 60
        case .aTrust: return 40
        case .tailscale: return 30
        case .unknown: return 20
        case .localIPC: return 10
        }
    }
}

enum KillSwitchAction: String, Codable, CaseIterable, Identifiable {
    case freezeSIGSTOP
    case terminateSIGTERM
    case alertOnly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .freezeSIGSTOP: return "冻结进程（不丢会话，代理恢复自动解冻）"
        case .terminateSIGTERM: return "自动退出进程（彻底掐断直连）"
        case .alertOnly: return "仅告警提示（不干预进程）"
        }
    }

    var shortLabel: String {
        switch self {
        case .freezeSIGSTOP: return "冻结防漏"
        case .terminateSIGTERM: return "自动退出"
        case .alertOnly: return "仅告警"
        }
    }
}

struct MonitoredAppConfig: Codable, Identifiable, Equatable, Hashable {
    var id: String
    var name: String
    var bundlePath: String?
    var processPatterns: [String]
    var enabled: Bool
    var isPriority: Bool
    var requireExplicitProxy: Bool
    var protectWithKillSwitch: Bool
    var freezeOnExitIPChange: Bool
    var iconSymbol: String
    var expectedCountries: String
    var expectedIPPrefix: String
    var probeURL: String
    var customProxyHost: String
    var customProxyPort: Int
    var customPolicyName: String
    var customRuleDomains: [String]

    enum CodingKeys: String, CodingKey {
        case id, name, bundlePath, processPatterns, enabled, isPriority, requireExplicitProxy, protectWithKillSwitch, freezeOnExitIPChange, iconSymbol
        case expectedCountries, expectedIPPrefix, probeURL
        case customProxyHost, customProxyPort, customPolicyName, customRuleDomains
    }

    init(
        id: String,
        name: String,
        bundlePath: String?,
        processPatterns: [String],
        enabled: Bool,
        isPriority: Bool,
        requireExplicitProxy: Bool,
        protectWithKillSwitch: Bool? = nil,
        freezeOnExitIPChange: Bool? = nil,
        iconSymbol: String,
        expectedCountries: String = "",
        expectedIPPrefix: String = "",
        probeURL: String = "https://1.1.1.1/cdn-cgi/trace",
        customProxyHost: String = "",
        customProxyPort: Int = 0,
        customPolicyName: String = "",
        customRuleDomains: [String] = []
    ) {
        self.id = id
        self.name = name
        self.bundlePath = bundlePath
        self.processPatterns = processPatterns
        self.enabled = enabled
        self.isPriority = isPriority
        self.requireExplicitProxy = requireExplicitProxy
        self.protectWithKillSwitch = protectWithKillSwitch ?? isPriority
        self.freezeOnExitIPChange = freezeOnExitIPChange ?? (id == "claude")
        self.iconSymbol = iconSymbol
        self.expectedCountries = expectedCountries
        self.expectedIPPrefix = expectedIPPrefix
        self.probeURL = probeURL
        self.customProxyHost = customProxyHost
        self.customProxyPort = customProxyPort
        self.customPolicyName = customPolicyName
        self.customRuleDomains = customRuleDomains
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        bundlePath = try c.decodeIfPresent(String.self, forKey: .bundlePath)
        processPatterns = try c.decodeIfPresent([String].self, forKey: .processPatterns) ?? []
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        let prio = try c.decodeIfPresent(Bool.self, forKey: .isPriority) ?? false
        isPriority = prio
        requireExplicitProxy = try c.decodeIfPresent(Bool.self, forKey: .requireExplicitProxy) ?? false
        protectWithKillSwitch = try c.decodeIfPresent(Bool.self, forKey: .protectWithKillSwitch) ?? prio
        freezeOnExitIPChange = try c.decodeIfPresent(Bool.self, forKey: .freezeOnExitIPChange) ?? (id == "claude")
        iconSymbol = try c.decodeIfPresent(String.self, forKey: .iconSymbol) ?? "app.badge.checkmark"
        expectedCountries = try c.decodeIfPresent(String.self, forKey: .expectedCountries) ?? ""
        expectedIPPrefix = try c.decodeIfPresent(String.self, forKey: .expectedIPPrefix) ?? ""
        probeURL = try c.decodeIfPresent(String.self, forKey: .probeURL) ?? Self.defaultProbeURL(for: id, appName: name)
        customProxyHost = try c.decodeIfPresent(String.self, forKey: .customProxyHost) ?? ""
        customProxyPort = try c.decodeIfPresent(Int.self, forKey: .customProxyPort) ?? 0
        customPolicyName = try c.decodeIfPresent(String.self, forKey: .customPolicyName) ?? ""
        customRuleDomains = try c.decodeIfPresent([String].self, forKey: .customRuleDomains) ?? []
    }

    static func defaultProbeURL(for id: String, appName: String = "") -> String {
        switch id.lowercased() {
        case "claude": return "https://claude.ai/cdn-cgi/trace"
        case "chatgpt", "codex", "codex-cli": return "https://chatgpt.com/cdn-cgi/trace"
        case "cursor": return "https://www.cloudflare.com/cdn-cgi/trace"
        case "grokbot": return "https://grok.com/cdn-cgi/trace"
        case "antigravity", "gemini-cli": return "https://speed.cloudflare.com/cdn-cgi/trace"
        case "google-chrome", "google", "chrome", "youtube": return "https://www.youtube.com/"
        default:
            let lowerName = appName.lowercased()
            if lowerName.contains("google") || lowerName.contains("chrome") || lowerName.contains("youtube") {
                return "https://www.youtube.com/"
            }
            return "https://1.1.1.1/cdn-cgi/trace"
        }
    }

    static func inferAppId(from name: String, existingIds: Set<String> = []) -> String {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base: String = {
            if lower.contains("claude") { return "claude" }
            if lower.contains("cursor") { return "cursor" }
            if lower.contains("antigravity") { return "antigravity" }
            if lower.contains("codex") && !lower.contains("cli") { return "codex" }
            if lower.contains("chatgpt") { return "chatgpt" }
            if lower.contains("grok") { return "grokbot" }
            let slug = lower.unicodeScalars.map { scalar -> Character in
                CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : "-"
            }
            let collapsed = String(slug)
                .split(separator: "-")
                .joined(separator: "-")
            return collapsed.isEmpty ? "custom-app" : collapsed
        }()
        if !existingIds.contains(base) {
            return base
        }
        var suffix = 2
        while existingIds.contains("\(base)-\(suffix)") {
            suffix += 1
        }
        return "\(base)-\(suffix)"
    }

    static func suggestedRuleDomains(forAppName name: String, id: String = "") -> [String] {
        let key = "\(id) \(name)".lowercased()
        if key.contains("chrome") || key.contains("google") {
            return ["google.com", "googleapis.com", "gstatic.com", "googleusercontent.com", "youtube.com", "googlevideo.com", "ytimg.com", "gemini.google.com", "aistudio.google.com"]
        }
        if key.contains("gemini") || key.contains("antigravity") {
            return ["gemini.google.com", "generativelanguage.googleapis.com", "aistudio.google.com", "makersuite.google.com", "antigravity.google", "cloudcode-pa.googleapis.com"]
        }
        if key.contains("claude") {
            return ["claude.ai", "claude.com", "anthropic.com", "claudeusercontent.com"]
        }
        if key.contains("chatgpt") || key.contains("openai") || key.contains("codex") {
            return ["openai.com", "chatgpt.com", "oaistatic.com", "oaiusercontent.com"]
        }
        if key.contains("cursor") {
            return ["cursor.sh", "cursor.com", "cursorapi.com", "anysphere.co"]
        }
        if key.contains("grok") {
            return ["x.ai", "grok.com", "grok.x.ai"]
        }
        if key.contains("perplexity") {
            return ["perplexity.ai", "pplx.ai"]
        }
        if key.contains("poe") {
            return ["poe.com"]
        }
        if key.contains("notion") {
            return ["notion.so", "notion.site", "notion-static.com"]
        }
        if key.contains("discord") {
            return ["discord.com", "discordapp.com", "discord.gg", "discord.media"]
        }
        if key.contains("telegram") {
            return ["telegram.org", "t.me", "tdesktop.com"]
        }
        if key.contains("youtube") {
            return ["youtube.com", "youtu.be", "googlevideo.com", "ytimg.com"]
        }
        if key.contains("github") {
            return ["github.com", "githubusercontent.com", "githubassets.com"]
        }
        if key.contains("twitter") || key == "x" {
            return ["x.com", "twitter.com", "twimg.com", "t.co"]
        }
        return []
    }

    var inferredProcessNames: [String] {
        var names: [String] = []
        var seen = Set<String>()
        func appendUnique(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.hasPrefix("@") else { return }
            if seen.insert(trimmed.lowercased()).inserted {
                names.append(trimmed)
            }
        }
        if let bundlePath, !bundlePath.isEmpty {
            let appBase = URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
            appendUnique(appBase)
        }
        for pat in processPatterns {
            let trimmed = pat.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasSuffix(".app") {
                appendUnique(URL(fileURLWithPath: trimmed).deletingPathExtension().lastPathComponent)
            } else if !trimmed.contains("/") {
                appendUnique(trimmed)
            }
        }
        if names.isEmpty {
            appendUnique(name)
        }
        return names
    }

    static func defaultProcessPatterns(forAppName name: String, id: String, bundlePath: String?) -> [String] {
        var patterns: [String] = []
        if let bundlePath, !bundlePath.isEmpty {
            patterns.append(bundlePath)
        }
        let key = "\(id) \(name)".lowercased()
        if key.contains("codex") && !key.contains("cli") {
            for extra in ["SkyComputerUseService", "com.openai.sky.CUAService", "codex"] where !patterns.contains(extra) {
                patterns.append(extra)
            }
        }
        if patterns.isEmpty {
            patterns.append(name)
        }
        return patterns
    }

    var builtInRuleServiceGroup: RuleServiceGroup? {
        switch id.lowercased() {
        case "claude": return .claude
        case "chatgpt", "codex", "codex-cli": return .openai
        case "cursor": return .cursor
        case "grokbot": return .grok
        case "antigravity", "gemini", "gemini-cli": return .gemini
        default: return nil
        }
    }

    var hasGeoFenceRule: Bool {
        !expectedCountries.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !expectedIPPrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasCustomProxy: Bool {
        customProxyPort > 0
    }

    /// True when exit probing reflects this app's own route rather than falling
    /// back to the global default node on a single-port domain-split proxy.
    var probeReflectsAppExit: Bool {
        if hasCustomProxy { return true }
        if customPolicyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        let trimmed = probeURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != "https://1.1.1.1/cdn-cgi/trace"
    }

    func resolvedProxy(globalHost: String, globalPort: Int) -> (host: String, port: Int) {
        if customProxyPort > 0 {
            let trimmedHost = customProxyHost.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmedHost.isEmpty ? "127.0.0.1" : trimmedHost, customProxyPort)
        }
        return (globalHost, globalPort)
    }
}

enum OnboardingExitIPChoice: String, Codable, Equatable {
    case unset
    case manualISP
    case lockedCurrent
    case skippedNoSensitiveAI
    case skippedClaudeNotRegistered
    case skippedLater
}

struct AppSettings: Codable, Equatable {
    var autoDetectProxy: Bool
    var proxyHost: String
    var proxyPort: Int
    var expectedExitIP: String
    var expectedExitCountry: String
    var refreshIntervalSeconds: Double
    var enableLeakNotifications: Bool
    var showSpeedInMenuBar: Bool
    var menuBarDisplayMode: MenuBarDisplayMode
    var killSwitchEnabled: Bool
    var killSwitchAction: KillSwitchAction
    var autoResumeOnProxyRestore: Bool
    var killSwitchOnExitIPDrift: Bool
    var exitProbeIntervalSeconds: Double
    var themeMode: AppThemeMode
    var settingsLayout: SettingsLayoutStyle
    var glassTint: Double
    var autoCheckUpdates: Bool
    var autoDownloadUpdates: Bool
    var receiveBetaUpdates: Bool
    var guardProxyEnabled: Bool
    var guardProxyPort: Int
    var guardProxyCacheTTLSeconds: Double
    var guardProxyStrictNoCache: Bool
    var guardProxyFailClosedOnQuit: Bool
    var onboardingCompleted: Bool
    var onboardingExitIPChoice: OnboardingExitIPChoice
    var preferredProxyNodeName: String
    var monitoredApps: [MonitoredAppConfig]

    var hasClaudeEnabled: Bool {
        monitoredApps.isEmpty || monitoredApps.contains { $0.id == "claude" && $0.enabled }
    }

    var isExistingConfiguredUser: Bool {
        onboardingCompleted
            || !expectedExitIP.isEmpty
            || !expectedExitCountry.isEmpty
            || killSwitchEnabled
            || guardProxyEnabled
    }

    enum CodingKeys: String, CodingKey {
        case autoDetectProxy, proxyHost, proxyPort
        case expectedExitIP, expectedExitCountry
        case expectedClaudeIP, expectedClaudeCountry
        case refreshIntervalSeconds, enableLeakNotifications, showSpeedInMenuBar, menuBarDisplayMode
        case killSwitchEnabled, killSwitchAction, autoResumeOnProxyRestore, killSwitchOnExitIPDrift, exitProbeIntervalSeconds
        case themeMode, settingsLayout, glassTint, autoCheckUpdates, autoDownloadUpdates, receiveBetaUpdates
        case guardProxyEnabled, guardProxyPort, guardProxyCacheTTLSeconds, guardProxyStrictNoCache, guardProxyFailClosedOnQuit
        case onboardingCompleted, onboardingExitIPChoice, preferredProxyNodeName
        case monitoredApps
    }

    init(
        autoDetectProxy: Bool = true,
        proxyHost: String = "127.0.0.1",
        proxyPort: Int = 1087,
        expectedExitIP: String = "",
        expectedExitCountry: String = "",
        refreshIntervalSeconds: Double = 3.0,
        enableLeakNotifications: Bool = true,
        showSpeedInMenuBar: Bool = true,
        menuBarDisplayMode: MenuBarDisplayMode = .globeWithUpDown,
        killSwitchEnabled: Bool = false,
        killSwitchAction: KillSwitchAction = .freezeSIGSTOP,
        autoResumeOnProxyRestore: Bool = true,
        killSwitchOnExitIPDrift: Bool = true,
        exitProbeIntervalSeconds: Double = 15.0,
        themeMode: AppThemeMode = .darkGlass,
        settingsLayout: SettingsLayoutStyle = .sidebar,
        glassTint: Double = 0.45,
        autoCheckUpdates: Bool = true,
        autoDownloadUpdates: Bool = true,
        receiveBetaUpdates: Bool = false,
        guardProxyEnabled: Bool = false,
        guardProxyPort: Int = 18999,
        guardProxyCacheTTLSeconds: Double = 3.0,
        guardProxyStrictNoCache: Bool = false,
        guardProxyFailClosedOnQuit: Bool = true,
        onboardingCompleted: Bool = false,
        onboardingExitIPChoice: OnboardingExitIPChoice = .unset,
        preferredProxyNodeName: String = "",
        monitoredApps: [MonitoredAppConfig] = []
    ) {
        self.autoDetectProxy = autoDetectProxy
        self.proxyHost = proxyHost
        self.proxyPort = proxyPort
        self.expectedExitIP = expectedExitIP
        self.expectedExitCountry = expectedExitCountry
        self.refreshIntervalSeconds = refreshIntervalSeconds
        self.enableLeakNotifications = enableLeakNotifications
        self.showSpeedInMenuBar = showSpeedInMenuBar
        self.menuBarDisplayMode = menuBarDisplayMode
        self.killSwitchEnabled = killSwitchEnabled
        self.killSwitchAction = killSwitchAction
        self.autoResumeOnProxyRestore = autoResumeOnProxyRestore
        self.killSwitchOnExitIPDrift = killSwitchOnExitIPDrift
        self.exitProbeIntervalSeconds = exitProbeIntervalSeconds
        self.themeMode = themeMode
        self.settingsLayout = settingsLayout
        self.glassTint = glassTint
        self.autoCheckUpdates = autoCheckUpdates
        self.autoDownloadUpdates = autoDownloadUpdates
        self.receiveBetaUpdates = receiveBetaUpdates
        self.guardProxyEnabled = guardProxyEnabled
        self.guardProxyPort = guardProxyPort
        self.guardProxyCacheTTLSeconds = guardProxyCacheTTLSeconds
        self.guardProxyStrictNoCache = guardProxyStrictNoCache
        self.guardProxyFailClosedOnQuit = guardProxyFailClosedOnQuit
        self.onboardingCompleted = onboardingCompleted
        self.onboardingExitIPChoice = onboardingExitIPChoice
        self.preferredProxyNodeName = preferredProxyNodeName
        self.monitoredApps = monitoredApps
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        autoDetectProxy = try c.decodeIfPresent(Bool.self, forKey: .autoDetectProxy) ?? true
        proxyHost = try c.decodeIfPresent(String.self, forKey: .proxyHost) ?? "127.0.0.1"
        proxyPort = try c.decodeIfPresent(Int.self, forKey: .proxyPort) ?? 1087
        expectedExitIP = try c.decodeIfPresent(String.self, forKey: .expectedExitIP)
            ?? c.decodeIfPresent(String.self, forKey: .expectedClaudeIP)
            ?? ""
        expectedExitCountry = try c.decodeIfPresent(String.self, forKey: .expectedExitCountry)
            ?? c.decodeIfPresent(String.self, forKey: .expectedClaudeCountry)
            ?? ""
        refreshIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .refreshIntervalSeconds) ?? 3.0
        enableLeakNotifications = try c.decodeIfPresent(Bool.self, forKey: .enableLeakNotifications) ?? true
        showSpeedInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .showSpeedInMenuBar) ?? true
        menuBarDisplayMode = try c.decodeIfPresent(MenuBarDisplayMode.self, forKey: .menuBarDisplayMode) ?? .globeWithUpDown
        killSwitchEnabled = try c.decodeIfPresent(Bool.self, forKey: .killSwitchEnabled) ?? false
        killSwitchAction = try c.decodeIfPresent(KillSwitchAction.self, forKey: .killSwitchAction) ?? .freezeSIGSTOP
        autoResumeOnProxyRestore = try c.decodeIfPresent(Bool.self, forKey: .autoResumeOnProxyRestore) ?? true
        killSwitchOnExitIPDrift = try c.decodeIfPresent(Bool.self, forKey: .killSwitchOnExitIPDrift) ?? true
        exitProbeIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .exitProbeIntervalSeconds) ?? 15.0
        themeMode = try c.decodeIfPresent(AppThemeMode.self, forKey: .themeMode) ?? .darkGlass
        settingsLayout = try c.decodeIfPresent(SettingsLayoutStyle.self, forKey: .settingsLayout) ?? .sidebar
        glassTint = try c.decodeIfPresent(Double.self, forKey: .glassTint) ?? 0.45
        autoCheckUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? true
        autoDownloadUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoDownloadUpdates) ?? true
        receiveBetaUpdates = try c.decodeIfPresent(Bool.self, forKey: .receiveBetaUpdates) ?? false
        let rawPort = try c.decodeIfPresent(Int.self, forKey: .guardProxyPort) ?? 18999
        guardProxyEnabled = try c.decodeIfPresent(Bool.self, forKey: .guardProxyEnabled) ?? false
        guardProxyPort = (rawPort >= 1024 && rawPort <= 65535) ? rawPort : 18999
        let rawTTL = try c.decodeIfPresent(Double.self, forKey: .guardProxyCacheTTLSeconds) ?? 3.0
        guardProxyCacheTTLSeconds = rawTTL > 0 ? min(30.0, max(0.5, rawTTL)) : 3.0
        guardProxyStrictNoCache = try c.decodeIfPresent(Bool.self, forKey: .guardProxyStrictNoCache) ?? false
        guardProxyFailClosedOnQuit = try c.decodeIfPresent(Bool.self, forKey: .guardProxyFailClosedOnQuit) ?? true
        onboardingCompleted = try c.decodeIfPresent(Bool.self, forKey: .onboardingCompleted) ?? false
        onboardingExitIPChoice = try c.decodeIfPresent(OnboardingExitIPChoice.self, forKey: .onboardingExitIPChoice) ?? .unset
        preferredProxyNodeName = try c.decodeIfPresent(String.self, forKey: .preferredProxyNodeName) ?? ""
        monitoredApps = try c.decodeIfPresent([MonitoredAppConfig].self, forKey: .monitoredApps) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(autoDetectProxy, forKey: .autoDetectProxy)
        try c.encode(proxyHost, forKey: .proxyHost)
        try c.encode(proxyPort, forKey: .proxyPort)
        try c.encode(expectedExitIP, forKey: .expectedExitIP)
        try c.encode(expectedExitCountry, forKey: .expectedExitCountry)
        try c.encode(refreshIntervalSeconds, forKey: .refreshIntervalSeconds)
        try c.encode(enableLeakNotifications, forKey: .enableLeakNotifications)
        try c.encode(showSpeedInMenuBar, forKey: .showSpeedInMenuBar)
        try c.encode(menuBarDisplayMode, forKey: .menuBarDisplayMode)
        try c.encode(killSwitchEnabled, forKey: .killSwitchEnabled)
        try c.encode(killSwitchAction, forKey: .killSwitchAction)
        try c.encode(autoResumeOnProxyRestore, forKey: .autoResumeOnProxyRestore)
        try c.encode(killSwitchOnExitIPDrift, forKey: .killSwitchOnExitIPDrift)
        try c.encode(exitProbeIntervalSeconds, forKey: .exitProbeIntervalSeconds)
        try c.encode(themeMode, forKey: .themeMode)
        try c.encode(settingsLayout, forKey: .settingsLayout)
        try c.encode(glassTint, forKey: .glassTint)
        try c.encode(autoCheckUpdates, forKey: .autoCheckUpdates)
        try c.encode(autoDownloadUpdates, forKey: .autoDownloadUpdates)
        try c.encode(receiveBetaUpdates, forKey: .receiveBetaUpdates)
        try c.encode(guardProxyEnabled, forKey: .guardProxyEnabled)
        try c.encode(guardProxyPort, forKey: .guardProxyPort)
        try c.encode(guardProxyCacheTTLSeconds, forKey: .guardProxyCacheTTLSeconds)
        try c.encode(guardProxyStrictNoCache, forKey: .guardProxyStrictNoCache)
        try c.encode(guardProxyFailClosedOnQuit, forKey: .guardProxyFailClosedOnQuit)
        try c.encode(onboardingCompleted, forKey: .onboardingCompleted)
        try c.encode(onboardingExitIPChoice, forKey: .onboardingExitIPChoice)
        try c.encode(preferredProxyNodeName, forKey: .preferredProxyNodeName)
        try c.encode(monitoredApps, forKey: .monitoredApps)
    }
}

struct GitHubReleaseAsset: Equatable, Sendable {
    let name: String
    let downloadURL: URL
    let size: Int64
    let sha256Digest: String?
}

struct UpdateReleaseInfo: Equatable, Sendable {
    let tagName: String
    let version: String
    let title: String
    let body: String
    let htmlURL: URL
    let isPrerelease: Bool
    let publishedAt: Date?
    let asset: GitHubReleaseAsset?
}

enum UpdateChangelogCategory: String, CaseIterable, Codable, Sendable {
    case feature = "新功能"
    case improvement = "改进"
    case fix = "修复"
}

struct UpdateChangelogItem: Equatable, Identifiable, Sendable {
    let id: String
    let category: UpdateChangelogCategory
    let text: String
    let version: String
}

struct UpdateChangelogSummary: Equatable, Sendable {
    let fromVersion: String
    let toVersion: String
    let versionCount: Int
    let versionRangeText: String
    let items: [UpdateChangelogItem]

    func items(for category: UpdateChangelogCategory) -> [UpdateChangelogItem] {
        items.filter { $0.category == category }
    }
}

struct DailyStatsRecord: Codable, Identifiable, Equatable {
    var id: String { dateKey }
    let dateKey: String
    var totalBytesIn: UInt64 = 0
    var totalBytesOut: UInt64 = 0
    var bytesByApp: [String: UInt64] = [:]
    var appNames: [String: String] = [:]
    var safeSamples: Int = 0
    var leakSamples: Int = 0
    var leakEvents: Int = 0
    var sessionIds: Set<String> = []
    var latencySumMs: Int = 0
    var latencyCount: Int = 0
    var monitoredSeconds: Double = 0

    var totalBytes: UInt64 { totalBytesIn + totalBytesOut }

    var averageLatencyMs: Int? {
        guard latencyCount > 0 else { return nil }
        return latencySumMs / latencyCount
    }

    var safetyPercent: Double {
        let total = safeSamples + leakSamples
        guard total > 0 else { return 100.0 }
        return Double(safeSamples) / Double(total) * 100.0
    }
}

struct ConnectionRecord: Identifiable, Hashable {
    let id: String
    let pid: Int32
    let processName: String
    let proto: String
    let localIP: String
    let localPort: Int
    let remoteIP: String
    let remotePort: Int
    let state: String
    let routeKind: RouteKind
    let isWebRTCLeak: Bool

    init(
        id: String,
        pid: Int32,
        processName: String,
        proto: String,
        localIP: String,
        localPort: Int,
        remoteIP: String,
        remotePort: Int,
        state: String,
        routeKind: RouteKind,
        isWebRTCLeak: Bool = false
    ) {
        self.id = id
        self.pid = pid
        self.processName = processName
        self.proto = proto
        self.localIP = localIP
        self.localPort = localPort
        self.remoteIP = remoteIP
        self.remotePort = remotePort
        self.state = state
        self.routeKind = routeKind
        self.isWebRTCLeak = isWebRTCLeak
    }

    var localEndpoint: String { "\(localIP):\(localPort)" }
    var remoteEndpoint: String { "\(remoteIP):\(remotePort)" }
}

enum WebRTCLeakState: String, Equatable, Codable {
    case safeProtected
    case safeBlocked
    case leaked
    case unknown
}

struct WebRTCProbeResult: Equatable {
    let status: WebRTCLeakState
    let stunExposedIP: String?
    let stunServer: String?
    let activeLeakApps: [String]
    let detail: String
    let checkedAt: Date
}

enum DNSLeakProbeStatus: String, Codable, Equatable {
    case safe
    case splitRouting
    case leaked
    case unknown
}

struct DNSLeakProbeResult: Equatable {
    let status: DNSLeakProbeStatus
    let resolverIP: String?
    let resolverGeo: String?
    let ednsIP: String?
    let ednsGeo: String?
    let proxyResolverIP: String?
    let proxyResolverGeo: String?
    let directResolverIP: String?
    let directResolverGeo: String?
    let probeScope: String?
    let detail: String
    let checkedAt: Date

    init(
        status: DNSLeakProbeStatus,
        resolverIP: String?,
        resolverGeo: String?,
        ednsIP: String?,
        ednsGeo: String?,
        proxyResolverIP: String? = nil,
        proxyResolverGeo: String? = nil,
        directResolverIP: String? = nil,
        directResolverGeo: String? = nil,
        probeScope: String? = nil,
        detail: String,
        checkedAt: Date
    ) {
        self.status = status
        self.resolverIP = resolverIP
        self.resolverGeo = resolverGeo
        self.ednsIP = ednsIP
        self.ednsGeo = ednsGeo
        self.proxyResolverIP = proxyResolverIP
        self.proxyResolverGeo = proxyResolverGeo
        self.directResolverIP = directResolverIP
        self.directResolverGeo = directResolverGeo
        self.probeScope = probeScope
        self.detail = detail
        self.checkedAt = checkedAt
    }
}

struct NetworkSessionRecord: Identifiable, Hashable {
    let id: String
    let appId: String
    let appName: String
    var processName: String
    let proto: String
    let remoteEndpoint: String
    var routeKind: RouteKind
    let firstSeen: Date
    var lastSeen: Date
    var hitCount: Int
    var isActive: Bool
}

struct FrozenAppInfo: Identifiable, Equatable {
    let id: String
    let appName: String
    let pids: [Int32]
    let frozenAt: Date
    let reason: String
}

struct TrafficPoint: Identifiable, Equatable {
    let id: UUID
    let timestamp: Date
    let bytesInPerSec: Double
    let bytesOutPerSec: Double
    let safeBytesPerSec: Double
    let leakBytesPerSec: Double

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        bytesInPerSec: Double,
        bytesOutPerSec: Double,
        safeBytesPerSec: Double = 0,
        leakBytesPerSec: Double = 0
    ) {
        self.id = id
        self.timestamp = timestamp
        self.bytesInPerSec = bytesInPerSec
        self.bytesOutPerSec = bytesOutPerSec
        self.safeBytesPerSec = safeBytesPerSec
        self.leakBytesPerSec = leakBytesPerSec
    }
}

enum LatencyQuality: Equatable {
    case fast
    case moderate
    case slow

    static func classify(ms: Int) -> LatencyQuality {
        if ms < 250 { return .fast }
        if ms < 700 { return .moderate }
        return .slow
    }

    var label: String {
        switch self {
        case .fast: return "流畅"
        case .moderate: return "一般"
        case .slow: return "偏慢"
        }
    }
}

enum CountryFlag {
    static func emoji(for code: String?) -> String {
        guard let code = code?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              code.count == 2,
              code.unicodeScalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }) else {
            return "🌐"
        }
        let base: UInt32 = 127397
        var scalars = String.UnicodeScalarView()
        for s in code.unicodeScalars {
            if let regional = UnicodeScalar(base + s.value) {
                scalars.append(regional)
            }
        }
        return String(scalars)
    }
}

struct AppNetworkSnapshot: Identifiable, Equatable {
    let config: MonitoredAppConfig
    let isRunning: Bool
    let pids: [Int32]
    let connections: [ConnectionRecord]
    let localIPCConnections: [ConnectionRecord]
    let totalBytesIn: UInt64
    let totalBytesOut: UInt64
    let speedInBps: Double
    let speedOutBps: Double
    let history: [TrafficPoint]
    let primaryRoute: RouteKind?
    let hasDirectLeak: Bool
    let hasWebRTCLeak: Bool
    let hasTunnelOnlyWarning: Bool
    let hasPartialTunnelWarning: Bool
    let isFrozen: Bool
    let appExitProbe: ExitProbeResult?
    let geoViolationMessage: String?
    let exitIPDriftMessage: String?

    init(
        config: MonitoredAppConfig,
        isRunning: Bool,
        pids: [Int32],
        connections: [ConnectionRecord],
        localIPCConnections: [ConnectionRecord],
        totalBytesIn: UInt64,
        totalBytesOut: UInt64,
        speedInBps: Double,
        speedOutBps: Double,
        history: [TrafficPoint],
        primaryRoute: RouteKind?,
        hasDirectLeak: Bool,
        hasWebRTCLeak: Bool = false,
        hasTunnelOnlyWarning: Bool,
        hasPartialTunnelWarning: Bool = false,
        isFrozen: Bool,
        appExitProbe: ExitProbeResult?,
        geoViolationMessage: String?,
        exitIPDriftMessage: String?
    ) {
        self.config = config
        self.isRunning = isRunning
        self.pids = pids
        self.connections = connections
        self.localIPCConnections = localIPCConnections
        self.totalBytesIn = totalBytesIn
        self.totalBytesOut = totalBytesOut
        self.speedInBps = speedInBps
        self.speedOutBps = speedOutBps
        self.history = history
        self.primaryRoute = primaryRoute
        self.hasDirectLeak = hasDirectLeak
        self.hasWebRTCLeak = hasWebRTCLeak
        self.hasTunnelOnlyWarning = hasTunnelOnlyWarning
        self.hasPartialTunnelWarning = hasPartialTunnelWarning
        self.isFrozen = isFrozen
        self.appExitProbe = appExitProbe
        self.geoViolationMessage = geoViolationMessage
        self.exitIPDriftMessage = exitIPDriftMessage
    }

    var id: String { config.id }

    func withUpdatedPolicy(
        config: MonitoredAppConfig,
        geoViolationMessage: String?,
        exitIPDriftMessage: String?
    ) -> AppNetworkSnapshot {
        AppNetworkSnapshot(
            config: config,
            isRunning: isRunning,
            pids: pids,
            connections: connections,
            localIPCConnections: localIPCConnections,
            totalBytesIn: totalBytesIn,
            totalBytesOut: totalBytesOut,
            speedInBps: speedInBps,
            speedOutBps: speedOutBps,
            history: history,
            primaryRoute: primaryRoute,
            hasDirectLeak: hasDirectLeak,
            hasWebRTCLeak: hasWebRTCLeak,
            hasTunnelOnlyWarning: hasTunnelOnlyWarning,
            hasPartialTunnelWarning: hasPartialTunnelWarning,
            isFrozen: isFrozen,
            appExitProbe: appExitProbe,
            geoViolationMessage: geoViolationMessage,
            exitIPDriftMessage: exitIPDriftMessage
        )
    }

    static func computeTunnelWarnings(
        requireExplicitProxy: Bool,
        proxyPortOpen: Bool,
        hasDirectLeak: Bool,
        connections: [ConnectionRecord]
    ) -> (tunOnly: Bool, partialTun: Bool) {
        guard requireExplicitProxy, proxyPortOpen, !hasDirectLeak else {
            return (false, false)
        }
        let hasExplicit = connections.contains { $0.routeKind == .proxyLock }
        let hasTun = connections.contains { $0.routeKind == .shadowrocketTUN }
        return (tunOnly: hasTun && !hasExplicit, partialTun: hasTun && hasExplicit)
    }

    var explicitProxyConnections: [ConnectionRecord] {
        connections.filter { $0.routeKind == .proxyLock }
    }

    var tunConnections: [ConnectionRecord] {
        connections.filter { $0.routeKind == .shadowrocketTUN }
    }

    var directLeakConnections: [ConnectionRecord] {
        connections.filter { $0.routeKind == .directLeak }
    }

    var explicitProxyProcesses: [String] {
        Self.uniqueProcessNames(from: explicitProxyConnections)
    }

    var tunProcesses: [String] {
        Self.uniqueProcessNames(from: tunConnections)
    }

    var directLeakProcesses: [String] {
        Self.uniqueProcessNames(from: directLeakConnections)
    }

    var hasMixedExplicitAndTun: Bool {
        !explicitProxyConnections.isEmpty && !tunConnections.isEmpty
    }

    func representativeConnections(limit: Int = 4) -> [ConnectionRecord] {
        guard limit > 0 else { return [] }
        var picked: [ConnectionRecord] = []
        var pickedIds = Set<String>()
        var seenRoute = Set<RouteKind>()
        var seenProcRoute = Set<String>()
        let ordered = connections.sorted { lhs, rhs in
            if lhs.routeKind.priorityRank != rhs.routeKind.priorityRank {
                return lhs.routeKind.priorityRank > rhs.routeKind.priorityRank
            }
            return lhs.processName < rhs.processName
        }
        // Pass 1: ensure every active route kind (e.g. directLeak, proxyLock, shadowrocketTUN) has a representative
        for conn in ordered where seenRoute.insert(conn.routeKind).inserted {
            picked.append(conn)
            pickedIds.insert(conn.id)
            seenProcRoute.insert("\(conn.processName)|\(conn.routeKind.rawValue)")
            if picked.count >= limit { return picked }
        }
        // Pass 2: add distinct (processName, routeKind) pairs
        for conn in ordered where !pickedIds.contains(conn.id) {
            let key = "\(conn.processName)|\(conn.routeKind.rawValue)"
            if seenProcRoute.insert(key).inserted {
                picked.append(conn)
                pickedIds.insert(conn.id)
                if picked.count >= limit { return picked }
            }
        }
        // Pass 3: fill any remaining slots
        for conn in ordered where !pickedIds.contains(conn.id) {
            picked.append(conn)
            pickedIds.insert(conn.id)
            if picked.count >= limit { break }
        }
        return picked
    }

    private static func uniqueProcessNames(from records: [ConnectionRecord]) -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        for rec in records {
            let name = rec.processName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            if seen.insert(name.lowercased()).inserted {
                names.append(name)
            }
        }
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}

struct TunnelInfo: Identifiable, Hashable {
    var id: String { interface }
    let interface: String
    let label: String
    let ips: [String]
}

/// 网卡在路由表里扮演的角色：判断一条连接走哪条路，看它的本机地址属于哪张网卡，
/// 而不是猜对端 IP 落在哪个网段。
enum InterfaceRole: String, Codable, Hashable {
    /// 接管了默认出口的隧道（Clash / Surge / Shadowrocket / sing-box TUN、全局 VPN）
    case fullTunnel
    /// 只接管部分网段的隧道（企业 VPN、aTrust 等），即真正的“内网”
    case splitTunnel
    /// Tailscale 等 Mesh 组网
    case mesh
    /// 物理网卡（Wi-Fi / 有线）：去公网就是直连
    case physical
}

/// IPv4 子网，用于判断对端是否就在本机所在局域网里。
struct IPv4Subnet: Equatable, Hashable {
    let network: UInt32
    let prefixLength: Int

    func contains(_ ip: UInt32) -> Bool {
        NetworkClassifier.matchesCIDR(ip, network: network, prefixLength: prefixLength)
    }
}

struct TunnelHealth: Equatable {
    /// 本机地址 → 所属网卡角色（由路由表推导）
    var localIPRoles: [String: InterfaceRole] = [:]
    /// 物理网卡所在的真实子网
    var localSubnets: [IPv4Subnet] = []
    var detectedProxyHost: String = "127.0.0.1"
    var detectedProxyPort: Int = 1087
    var detectedProxySource: String = "检测中"
    var proxyPortOpen: Bool = false
    var detectedProxyAppName: String? = nil
    var detectedProxyAppPath: String? = nil
    var shadowrocketTunnelUp: Bool = false
    var shadowrocketInterface: String? = nil
    var shadowrocketIPs: Set<String> = []
    var aTrustTunnelUp: Bool = false
    var aTrustInterface: String? = nil
    var aTrustIPs: Set<String> = []
    var tailscaleTunnelUp: Bool = false
    var tailscaleInterface: String? = nil
    var tailscaleIPs: Set<String> = []
    var activeTunnels: [TunnelInfo] = []
    var claudeSettingsBound: Bool = false
    var claudeBoundToGuardProxy: Bool = false
    var claudeBaseURL: String? = nil
}

struct ExitProbeResult: Equatable {
    let targetName: String
    let ip: String?
    let country: String?
    let colo: String?
    let latencyMs: Int?
    let error: String?
    let checkedAt: Date
    let matchesExpected: Bool?
}

struct ExitIPQuality: Equatable {
    let ip: String
    let country: String
    let city: String
    let org: String
    let isp: String
    let asn: String
    let isHostingDatacenter: Bool
    let isUnsupportedForClaude: Bool
    let verdict: String
    let riskHint: String?
    let timezone: String?
    let timezoneOffsetSeconds: Int?

    init(
        ip: String,
        country: String,
        city: String,
        org: String,
        isp: String,
        asn: String,
        isHostingDatacenter: Bool,
        isUnsupportedForClaude: Bool,
        verdict: String,
        riskHint: String?,
        timezone: String? = nil,
        timezoneOffsetSeconds: Int? = nil
    ) {
        self.ip = ip
        self.country = country
        self.city = city
        self.org = org
        self.isp = isp
        self.asn = asn
        self.isHostingDatacenter = isHostingDatacenter
        self.isUnsupportedForClaude = isUnsupportedForClaude
        self.verdict = verdict
        self.riskHint = riskHint
        self.timezone = timezone
        self.timezoneOffsetSeconds = timezoneOffsetSeconds
    }
}

struct LeakAlert: Identifiable, Codable, Equatable {
    let id: UUID
    let timestamp: Date
    let appName: String
    let processName: String
    let pid: Int32
    let localEndpoint: String
    let remoteEndpoint: String
    let severity: String
    let message: String

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        appName: String,
        processName: String,
        pid: Int32,
        localEndpoint: String,
        remoteEndpoint: String,
        severity: String,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.appName = appName
        self.processName = processName
        self.pid = pid
        self.localEndpoint = localEndpoint
        self.remoteEndpoint = remoteEndpoint
        self.severity = severity
        self.message = message
    }
}

enum OverallStatus: Equatable {
    case safe
    case warning
    case leak

    var title: String {
        switch self {
        case .safe: return "安全受控"
        case .warning: return "代理警示"
        case .leak: return "直连泄漏!"
        }
    }

    var color: Color {
        AppPalette.dark.color(for: self)
    }
}

// MARK: - Feature 2: Health Audit Score
enum HealthFixAction: String, Equatable {
    case bindClaudeCLI
    case openFirewallSettings
    case lockExitIP
    case enableKillSwitch
    case probeExitNow
    case openProxySettings
    case openAppsSettings
    case openKillSwitchSettings
    case openSystemProxySettings
    case openSystemNetworkSettings
    case openSystemDateTimeSettings
    case launchDetectedProxyApp
    case jumpToLeakSessions
    case jumpToRules
    case patchNoResolve
}

struct HealthCheckItem: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let guidance: String?
    let points: Int
    let maxPoints: Int
    let passed: Bool
    let fixTitle: String?
    let fixAction: HealthFixAction?
    let secondaryTitle: String?
    let secondaryAction: HealthFixAction?
    let isAdvisory: Bool

    init(
        id: String,
        title: String,
        detail: String,
        guidance: String?,
        points: Int,
        maxPoints: Int,
        passed: Bool,
        fixTitle: String?,
        fixAction: HealthFixAction?,
        secondaryTitle: String?,
        secondaryAction: HealthFixAction?,
        isAdvisory: Bool = false
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.guidance = guidance
        self.points = points
        self.maxPoints = maxPoints
        self.passed = passed
        self.fixTitle = fixTitle
        self.fixAction = fixAction
        self.secondaryTitle = secondaryTitle
        self.secondaryAction = secondaryAction
        self.isAdvisory = isAdvisory
    }
}

struct HealthAuditReport: Equatable {
    let score: Int
    let items: [HealthCheckItem]
    let auditedAt: Date
}

// MARK: - Feature 3: Rule Generator
enum RuleClientFormat: String, CaseIterable, Identifiable {
    case shadowrocket = "Shadowrocket"
    case clash = "Clash / FlClash / Stash"
    case surge = "Surge"
    case quantumultX = "Quantumult X"
    case loon = "Loon"
    case surfboard = "Surfboard"
    case singBox = "sing-box / V2Ray"

    var id: String { rawValue }

    var fileExtension: String {
        switch self {
        case .shadowrocket: return "module"
        case .clash: return "yaml"
        case .surge: return "sgmodule"
        case .quantumultX: return "list"
        case .loon: return "plugin"
        case .surfboard: return "conf"
        case .singBox: return "json"
        }
    }
}

enum RuleServiceGroup: String, CaseIterable, Identifiable {
    case claude = "Claude"
    case openai = "OpenAI / ChatGPT"
    case cursor = "Cursor"
    case grok = "Grok / xAI"
    case gemini = "Gemini / Antigravity"

    var id: String { rawValue }
}

// MARK: - Feature 4: Dry-Run Simulator
struct DryRunStepResult: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let passed: Bool
}

struct DryRunReport: Equatable {
    let steps: [DryRunStepResult]
    let overallPassed: Bool
    let executedAt: Date
}

// MARK: - Feature 5: AI Session & Token Analytics
struct AIDailySessionBucket: Equatable {
    var turns: Int = 0
    var sessionKeys: Set<String> = []
    var totalTokens: Int = 0
}

struct AISessionSummary: Equatable {
    let todayTurns: Int
    let weekTurns: Int
    let todaySessions: Int
    let weekSessions: Int
    let todayInputTokens: Int
    let todayOutputTokens: Int
    let todayCacheReadTokens: Int
    let weekTotalTokens: Int
    let lastActiveModel: String?
    let scannedFiles: Int
    let dailyBuckets: [String: AIDailySessionBucket]

    init(
        todayTurns: Int,
        weekTurns: Int,
        todaySessions: Int,
        weekSessions: Int,
        todayInputTokens: Int,
        todayOutputTokens: Int,
        todayCacheReadTokens: Int,
        weekTotalTokens: Int,
        lastActiveModel: String?,
        scannedFiles: Int,
        dailyBuckets: [String: AIDailySessionBucket] = [:]
    ) {
        self.todayTurns = todayTurns
        self.weekTurns = weekTurns
        self.todaySessions = todaySessions
        self.weekSessions = weekSessions
        self.todayInputTokens = todayInputTokens
        self.todayOutputTokens = todayOutputTokens
        self.todayCacheReadTokens = todayCacheReadTokens
        self.weekTotalTokens = weekTotalTokens
        self.lastActiveModel = lastActiveModel
        self.scannedFiles = scannedFiles
        self.dailyBuckets = dailyBuckets
    }

    var todayTotalTokens: Int {
        todayInputTokens + todayOutputTokens + todayCacheReadTokens
    }

    func aggregate(forDateKeys keys: [String]) -> (turns: Int, sessions: Int, totalTokens: Int) {
        var turns = 0
        var totalTokens = 0
        var sessionKeys = Set<String>()
        for key in keys {
            guard let bucket = dailyBuckets[key] else { continue }
            turns += bucket.turns
            totalTokens += bucket.totalTokens
            sessionKeys.formUnion(bucket.sessionKeys)
        }
        return (turns, sessionKeys.count, totalTokens)
    }

    static let empty = AISessionSummary(
        todayTurns: 0,
        weekTurns: 0,
        todaySessions: 0,
        weekSessions: 0,
        todayInputTokens: 0,
        todayOutputTokens: 0,
        todayCacheReadTokens: 0,
        weekTotalTokens: 0,
        lastActiveModel: nil,
        scannedFiles: 0,
        dailyBuckets: [:]
    )
}

enum ByteFormatter {
    static func speed(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 1024 {
            return "\(Int(bytesPerSec)) B/s"
        } else if bytesPerSec < 1024 * 1024 {
            return String(format: "%.1f KB/s", bytesPerSec / 1024.0)
        } else {
            return String(format: "%.2f MB/s", bytesPerSec / (1024.0 * 1024.0))
        }
    }

    static func compactSpeed(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 1024 {
            return "\(Int(bytesPerSec))B"
        } else if bytesPerSec < 1024 * 1024 {
            return "\(Int((bytesPerSec / 1024.0).rounded()))K"
        } else {
            return String(format: "%.1fM", bytesPerSec / (1024.0 * 1024.0))
        }
    }

    static func total(_ bytes: UInt64) -> String {
        let val = Double(bytes)
        if val < 1024 {
            return "\(bytes) B"
        } else if val < 1024 * 1024 {
            return String(format: "%.1f KB", val / 1024.0)
        } else if val < 1024 * 1024 * 1024 {
            return String(format: "%.1f MB", val / (1024.0 * 1024.0))
        } else {
            return String(format: "%.2f GB", val / (1024.0 * 1024.0 * 1024.0))
        }
    }

    static func tokens(_ count: Int) -> String {
        let val = Double(count)
        if count < 1000 { return "\(count)" }
        if val < 1_000_000 { return String(format: "%.1fK", val / 1000.0) }
        return String(format: "%.2fM", val / 1_000_000.0)
    }

    static func duration(_ interval: TimeInterval) -> String {
        let sec = max(0, Int(interval))
        if sec < 60 { return "\(sec)s" }
        if sec < 3600 { return "\(sec / 60)m\(sec % 60)s" }
        return "\(sec / 3600)h\((sec % 3600) / 60)m"
    }
}
