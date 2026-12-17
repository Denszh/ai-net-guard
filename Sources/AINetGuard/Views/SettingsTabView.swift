import AppKit
import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable {
    case statusBar = "状态栏"
    case appearance = "外观布局"
    case protectionAndProxy = "防护与出口"
    case apps = "监控应用"
    case cliMcp = "CLI / MCP"
    case general = "设置"
    case about = "关于"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .statusBar: return "globe"
        case .appearance: return "sparkles"
        case .protectionAndProxy: return "lock.shield"
        case .apps: return "square.grid.2x2"
        case .cliMcp: return "terminal"
        case .general: return "gearshape"
        case .about: return "info.circle"
        }
    }
}

@MainActor
final class SettingsRouter: ObservableObject {
    static let shared = SettingsRouter()
    @Published var selectedSection: SettingsSection = .statusBar
}

struct SettingsWindowView: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.colorScheme) private var systemColorScheme
    @ObservedObject private var router = SettingsRouter.shared
    @Namespace private var settingsNavNS

    private var palette: AppPalette {
        AppPalette.resolve(mode: engine.settings.themeMode, systemScheme: systemColorScheme)
    }

    var body: some View {
        Group {
            if engine.settings.settingsLayout == .sidebar {
                sidebarLayout
            } else {
                singleColumnLayout
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PopoverBackdrop().ignoresSafeArea())
        .environment(\.appPalette, palette)
        .environment(\.glassTint, engine.settings.glassTint)
        .preferredColorScheme(engine.settings.themeMode.preferredScheme)
    }

    // MARK: - Transparent Glass Left Sidebar Layout
    private var sidebarLayout: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(SettingsSection.allCases) { sec in
                            let isSelected = router.selectedSection == sec
                            Button {
                                router.selectedSection = sec
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: sec.icon)
                                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                        .frame(width: 16)
                                        .foregroundStyle(isSelected ? palette.tunnel : palette.textSecondary)
                                    Text(L10n.t(sec.rawValue))
                                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                        .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6.5)
                                .background {
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(palette.isDark ? Color.white.opacity(0.14) : Color.white.opacity(0.72))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .strokeBorder(palette.isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.08), lineWidth: 0.5)
                                            )
                                            .matchedGeometryEffect(id: "settingsNavPill", in: settingsNavNS)
                                    }
                                }
                                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .animation(AppMotion.snappy, value: router.selectedSection)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 8)
                }
                .scrollIndicators(.hidden)

                Spacer(minLength: 0)

                Button {
                    OnboardingWindowController.shared.show(engine: engine, initialStep: .scan)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("打开配置向导")
                            .font(.system(size: 11.5, weight: .semibold))
                        Spacer()
                    }
                    .foregroundStyle(palette.tunnel)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .liquidGlassPill(tint: palette.tunnel.opacity(0.14))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
                .help("重新打开 5 步配置向导")

                Text("AI NetGuard v\(UpdateManager.currentVersion)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                    .padding(.bottom, 12)
            }
            .frame(width: 168)

            Divider().ignoresSafeArea(edges: .top)

            ZStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(L10n.t(router.selectedSection.rawValue))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)

                        SettingsSectionsContent(onlySection: router.selectedSection)
                            .environmentObject(engine)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(router.selectedSection)
                .transition(.opacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .animation(AppMotion.tabFade, value: router.selectedSection)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Single Column Layout
    private var singleColumnLayout: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                SelfAppIconView(size: 22)
                Text("AI NetGuard 设置")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 10)

            PanelDivider()

            ScrollViewReader { proxy in
                ScrollView {
                    SettingsSectionsContent(onlySection: nil)
                        .environmentObject(engine)
                        .padding(14)
                }
                .onAppear {
                    proxy.scrollTo(router.selectedSection, anchor: .top)
                }
                .onChange(of: router.selectedSection) { _, target in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(target, anchor: .top)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LanguageSettingsCard: View {
    @AppStorage(L10n.overrideKey) private var uiLanguage = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L10n.t("界面语言"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)

            Picker("", selection: $uiLanguage) {
                Text(L10n.t("跟随系统")).tag("")
                Text(L10n.t("简体中文")).tag("zh-Hans")
                Text("English").tag("en")
            }
            .pickerStyle(.segmented)
        }
    }
}

struct SettingsSectionsContent: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.appPalette) private var palette
    @ObservedObject private var updater = UpdateManager.shared
    @ObservedObject private var starStore = StarPromptStore.shared
    let onlySection: SettingsSection?

    @State private var installedApps: [InstalledAppInfo] = ConfigStore.scanInstalledApplications()
    @State private var appAddTab: Int = 0
    @State private var appSearchQuery: String = ""
    @State private var customName: String = ""
    @State private var customPattern: String = ""
    @State private var launchAtLogin: Bool = ConfigStore.isLaunchAtLoginEnabled()
    @State private var cliLockFeedback: String? = nil
    @State private var cliInstallFeedback: String? = nil
    @State private var isCLIInstalled: Bool = AgentPromptBuilder.isCLIInstalled()
    @State private var statsClearedFeedback: Bool = false
    @State private var expandedGeoAppId: String? = nil
    @State private var showAdvancedProbeForAppId: String? = nil
    @State private var pendingDeleteApp: MonitoredAppConfig? = nil
    @State private var quickRouteCountries: String = ""
    @State private var quickRoutePolicy: String = ""
    @State private var quickRoutePort: Int = 0
    @State private var appActionFeedback: String? = nil
    @State private var quickRouteTarget: QuickRouteTarget? = nil
    @State private var disabledRouteGuideApp: MonitoredAppConfig? = nil
    @State private var showUpdateSheet: Bool = false
    @State private var showFeedbackSheet: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if onlySection == nil || onlySection == .statusBar {
                menuBarStyleSection.id(SettingsSection.statusBar)
            }
            if onlySection == nil || onlySection == .appearance {
                appearanceSection.id(SettingsSection.appearance)
            }
            if onlySection == nil || onlySection == .protectionAndProxy {
                VStack(alignment: .leading, spacing: 12) {
                    killSwitchSection
                    proxyAndVerificationSection
                }
                .id(SettingsSection.protectionAndProxy)
            }
            if onlySection == nil || onlySection == .apps {
                VStack(alignment: .leading, spacing: 12) {
                    monitoredAppsSection
                    addAppSection
                }
                .id(SettingsSection.apps)
            }
            if onlySection == nil || onlySection == .cliMcp {
                cliMcpSection.id(SettingsSection.cliMcp)
            }
            if onlySection == nil || onlySection == .general {
                behaviorSection.id(SettingsSection.general)
            }
            if onlySection == nil || onlySection == .about {
                VStack(alignment: .leading, spacing: 12) {
                    aboutSection
                    softwareUpdateCard
                }
                .id(SettingsSection.about)
            }
        }
        .alert(
            "确认移除监控应用？",
            isPresented: Binding(
                get: { pendingDeleteApp != nil },
                set: { if !$0 { pendingDeleteApp = nil } }
            ),
            presenting: pendingDeleteApp
        ) { app in
            Button("取消", role: .cancel) {
                pendingDeleteApp = nil
            }
            Button("确认移除", role: .destructive) {
                removeApp(appId: app.id)
                pendingDeleteApp = nil
            }
        } message: { app in
            Text("将从监控列表移除「\(app.name)」及其独立代理/风控配置，移除后可随时在下方重新添加。")
        }
        .sheet(item: $quickRouteTarget) { target in
            AppRouteQuickSheet(appId: target.id)
                .environmentObject(engine)
        }
        .sheet(isPresented: $showUpdateSheet) {
            UpdateChangelogSheet(
                activeProxyHost: engine.tunnelHealth.proxyPortOpen ? engine.tunnelHealth.detectedProxyHost : nil,
                activeProxyPort: engine.tunnelHealth.proxyPortOpen ? engine.tunnelHealth.detectedProxyPort : nil,
                compact: false,
                onDismiss: { showUpdateSheet = false }
            )
            .environmentObject(engine)
            .environment(\.appPalette, palette)
        }
        .sheet(isPresented: $showFeedbackSheet) {
            IssueFeedbackSheet(onDismiss: { showFeedbackSheet = false })
                .environmentObject(engine)
                .environment(\.appPalette, palette)
        }
    }

    private var menuBarStyleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("图标样式")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                Spacer()
                HStack(spacing: 4) {
                    Image(nsImage: MenuBarIconRenderer.image(
                        frameIndex: engine.settings.menuBarDisplayMode.isAnimated ? 4 : 2,
                        isAlert: false
                    ))
                    .renderingMode(.template)
                    if !engine.menuBarLabelText.isEmpty {
                        Text(L10n.t(engine.menuBarLabelText))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                    }
                }
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .liquidGlassPill()
            }

            VStack(spacing: 4) {
                ForEach(MenuBarDisplayMode.allCases) { mode in
                    let isSelected = engine.settings.menuBarDisplayMode == mode
                    Button {
                        var s = engine.settings
                        s.menuBarDisplayMode = mode
                        engine.updateSettings(s)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 12))
                                .foregroundStyle(isSelected ? palette.safe : palette.textMuted)
                            Text(L10n.t(mode.displayName))
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(palette.textPrimary)
                            Spacer()
                            if mode.isAnimated {
                                Text("动态")
                                    .font(.system(size: 9, weight: .semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(palette.tunnel.opacity(0.18))
                                    .foregroundStyle(palette.tunnel)
                                    .clipShape(Capsule())
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(isSelected ? palette.tunnel.opacity(0.18) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(10)
        .liquidGlassCard(cornerRadius: 11)
    }

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            LanguageSettingsCard()

            VStack(alignment: .leading, spacing: 5) {
                Text("设置页布局")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)

                Picker("", selection: Binding(
                    get: { engine.settings.settingsLayout },
                    set: { var s = engine.settings; s.settingsLayout = $0; engine.updateSettings(s) }
                )) {
                    ForEach(SettingsLayoutStyle.allCases) { style in
                        Text(L10n.t(style.displayName)).tag(style)
                    }
                }
                .pickerStyle(.segmented)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("玻璃材质主题")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)

                Picker("", selection: Binding(
                    get: { engine.settings.themeMode },
                    set: { var s = engine.settings; s.themeMode = $0; engine.updateSettings(s) }
                )) {
                    ForEach(AppThemeMode.allCases) { mode in
                        Text(L10n.t(mode.displayName)).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("玻璃着色深度")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                    Spacer()
                    Text("\(Int((engine.settings.glassTint * 100).rounded()))%")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(palette.textSecondary)
                    if abs(engine.settings.glassTint - 0.45) > 0.02 {
                        Button("恢复默认") {
                            var s = engine.settings
                            s.glassTint = 0.45
                            engine.updateSettings(s)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(palette.tunnel)
                    }
                }

                Slider(
                    value: Binding(
                        get: { engine.settings.glassTint },
                        set: { val in
                            var s = engine.settings
                            s.glassTint = val
                            engine.updateSettings(s)
                        }
                    ),
                    in: 0.0...1.0
                )
                .controlSize(.small)

                HStack {
                    Text("极透玻璃")
                    Spacer()
                    Text("高对比磨砂")
                }
                .font(.system(size: 9.5))
                .foregroundStyle(palette.textMuted)
            }
        }
        .padding(10)
        .liquidGlassCard(cornerRadius: 11)
    }

    private var killSwitchSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("启用断网防漏保护")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { engine.settings.killSwitchEnabled },
                    set: { val in
                        var s = engine.settings
                        s.killSwitchEnabled = val
                        engine.updateSettings(s)
                        if !val { engine.resumeAllFrozenApps() }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }

            VStack(spacing: 4) {
                ForEach(KillSwitchAction.allCases) { act in
                    let isSelected = engine.settings.killSwitchAction == act
                    Button {
                        var s = engine.settings
                        s.killSwitchAction = act
                        engine.updateSettings(s)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 11.5))
                                .foregroundStyle(isSelected ? palette.safe : palette.textMuted)
                            Text(L10n.t(act.displayName))
                                .font(.system(size: 11))
                                .foregroundStyle(palette.textPrimary)
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(isSelected ? palette.safe.opacity(0.16) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Toggle("代理恢复后自动解冻", isOn: Binding(
                get: { engine.settings.autoResumeOnProxyRestore },
                set: { var s = engine.settings; s.autoResumeOnProxyRestore = $0; engine.updateSettings(s) }
            ))
            .font(.system(size: 11))
            .foregroundStyle(palette.textPrimary)

            VStack(alignment: .leading, spacing: 2) {
                Toggle("出口 IP 变动时触发断网保护", isOn: Binding(
                    get: { engine.settings.killSwitchOnExitIPDrift },
                    set: { var s = engine.settings; s.killSwitchOnExitIPDrift = $0; engine.updateSettings(s) }
                ))
                .font(.system(size: 11))
                .foregroundStyle(palette.textPrimary)
                Text("同国家切节点（如住宅 IP → 机房 IP）也会拦截；在「监控应用」中勾选「锁IP」生效")
                    .font(.system(size: 9.5))
                    .foregroundStyle(palette.textMuted)
            }

            Divider().opacity(0.2)

            HStack {
                Text("Claude CLI 代理锁定")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                let isBound = engine.tunnelHealth.claudeSettingsBound
                Button(L10n.t(isBound ? "解除锁定" : "立即锁定")) {
                    let host = engine.tunnelHealth.detectedProxyHost
                    let port = engine.tunnelHealth.detectedProxyPort
                    let res = ConfigStore.toggleClaudeCLIProxyLock(enable: !isBound, host: host, port: port)
                    switch res {
                    case .success(let msg): cliLockFeedback = msg
                    case .failure(let err): cliLockFeedback = err.localizedDescription
                    }
                    Task { await engine.refreshSample() }
                }
                .controlSize(.small)
            }

            if let msg = cliLockFeedback {
                Text(L10n.t(msg))
                    .font(.system(size: 10))
                    .foregroundStyle(palette.safe)
            }
        }
        .padding(10)
        .liquidGlassCard(cornerRadius: 11)
    }

    private var proxyAndVerificationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("自动识别系统代理 / 本地端口", isOn: Binding(
                get: { engine.settings.autoDetectProxy },
                set: { var s = engine.settings; s.autoDetectProxy = $0; engine.updateSettings(s) }
            ))
            .font(.system(size: 11.5))
            .foregroundStyle(palette.textPrimary)

            if !engine.settings.autoDetectProxy {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("地址").font(.system(size: 10)).foregroundStyle(palette.textSecondary)
                        TextField("127.0.0.1", text: Binding(
                            get: { engine.settings.proxyHost },
                            set: { var s = engine.settings; s.proxyHost = $0; engine.updateSettings(s) }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("端口").font(.system(size: 10)).foregroundStyle(palette.textSecondary)
                        TextField("1087", value: Binding(
                            get: { engine.settings.proxyPort },
                            set: { var s = engine.settings; s.proxyPort = $0; engine.updateSettings(s) }
                        ), format: .number)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(width: 72)
                    }
                }
            } else {
                Text("\(engine.tunnelHealth.detectedProxySource) · \(engine.tunnelHealth.detectedProxyHost):\(String(engine.tunnelHealth.detectedProxyPort))")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(palette.safe)
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("基准出口 IP").font(.system(size: 10)).foregroundStyle(palette.textSecondary)
                    TextField("可选，如 198.51.100.42", text: Binding(
                        get: { engine.settings.expectedExitIP },
                        set: { var s = engine.settings; s.expectedExitIP = $0; engine.updateSettings(s) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("国家").font(.system(size: 10)).foregroundStyle(palette.textSecondary)
                    TextField("留空不限", text: Binding(
                        get: { engine.settings.expectedExitCountry },
                        set: { var s = engine.settings; s.expectedExitCountry = $0.uppercased(); engine.updateSettings(s) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 64)
                }
            }

            HStack {
                Text("出口 IP 检测间隔")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Picker("", selection: Binding(
                    get: { engine.settings.exitProbeIntervalSeconds },
                    set: { var s = engine.settings; s.exitProbeIntervalSeconds = $0; engine.updateSettings(s) }
                )) {
                    Text("10s").tag(10.0)
                    Text("15s").tag(15.0)
                    Text("30s").tag(30.0)
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
            }
        }
        .padding(10)
        .liquidGlassCard(cornerRadius: 11)
    }

    private var monitoredAppsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("⭐ 优先展示 · 🛡️ 断网拦截 · 🌐 地区限制 · 固定IP · 强制走代理")
                .font(.system(size: 10))
                .foregroundStyle(palette.textSecondary)

            ForEach(engine.settings.monitoredApps) { app in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        AppIconView(bundlePath: app.bundlePath, fallbackSymbol: app.iconSymbol, size: 20)

                        Text(L10n.t(app.name))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)

                        Spacer()

                        let hasCustomConfig = app.hasGeoFenceRule || app.hasCustomProxy || !app.customPolicyName.isEmpty
                        Button {
                            expandedGeoAppId = (expandedGeoAppId == app.id) ? nil : app.id
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 11))
                                .foregroundStyle(hasCustomConfig ? palette.tunnel : palette.textMuted)
                        }
                        .buttonStyle(.plain)
                        .help("单应用独立配置（地区围栏 / 独立代理端口 / 规则节点名）")

                        Button {
                            togglePriority(appId: app.id)
                        } label: {
                            Image(systemName: app.isPriority ? "pin.fill" : "pin")
                                .font(.system(size: 11))
                                .foregroundStyle(app.isPriority ? palette.warning : palette.textMuted)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t(app.isPriority ? "取消置顶" : "置顶显示到看板路径"))

                        Button {
                            toggleKillSwitch(appId: app.id)
                        } label: {
                            Image(systemName: app.protectWithKillSwitch ? "lock.shield.fill" : "lock.shield")
                                .font(.system(size: 11))
                                .foregroundStyle(app.protectWithKillSwitch ? palette.safe : palette.textMuted)
                        }
                        .buttonStyle(.plain)

                        Button {
                            toggleFreezeOnExitIPChange(appId: app.id)
                        } label: {
                            Text("锁IP")
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(app.freezeOnExitIPChange ? palette.tunnel.opacity(0.22) : palette.pillBg)
                                .foregroundStyle(app.freezeOnExitIPChange ? palette.tunnel : palette.textSecondary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("出口 IP 变动时触发断网保护（防同区切 IP 封号）")

                        Button {
                            toggleRequireExplicitProxy(appId: app.id)
                        } label: {
                            Text("严检")
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(app.requireExplicitProxy ? palette.safe.opacity(0.20) : palette.pillBg)
                                .foregroundStyle(app.requireExplicitProxy ? palette.safe : palette.textSecondary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        Toggle("", isOn: Binding(
                            get: { app.enabled },
                            set: { setAppEnabled(appId: app.id, enabled: $0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)

                        if app.id != "claude" {
                            Button {
                                pendingDeleteApp = app
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(palette.danger)
                            }
                            .buttonStyle(.plain)
                            .help("移除监控应用")
                        }
                    }

                    if expandedGeoAppId == app.id {
                        Divider().opacity(0.2)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                TextField("允许国家 (如 US / JP / !CN)", text: geoCountriesBinding(for: app.id))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 10.5, design: .monospaced))
                                TextField("IP 前缀 (如 198.51.100.)", text: geoIPPrefixBinding(for: app.id))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 10.5, design: .monospaced))
                            }
                            HStack(spacing: 6) {
                                TextField("规则节点/策略组名 (如 US-Node)", text: customPolicyNameBinding(for: app.id))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 10.5, design: .monospaced))
                                TextField("独立代理IP (如 127.0.0.1)", text: customProxyHostBinding(for: app.id))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 10.5, design: .monospaced))
                                TextField("端口 (0=全局)", value: customProxyPortBinding(for: app.id), format: .number)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .frame(width: 84)
                            }
                            HStack(spacing: 6) {
                                TextField("规则域名 (逗号分隔，如 google.com,googleapis.com)", text: customDomainsBinding(for: app.id))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 10.5, design: .monospaced))
                                let suggested = MonitoredAppConfig.suggestedRuleDomains(forAppName: app.name, id: app.id)
                                if !suggested.isEmpty && app.customRuleDomains.isEmpty {
                                    Button("自动填域名") {
                                        var s = engine.settings
                                        if let idx = s.monitoredApps.firstIndex(where: { $0.id == app.id }) {
                                            s.monitoredApps[idx].customRuleDomains = suggested
                                            engine.updateSettings(s)
                                        }
                                    }
                                    .controlSize(.mini)
                                }
                            }
                            HStack(spacing: 6) {
                                Button("换节点 / 改道") {
                                    quickRouteTarget = QuickRouteTarget(id: app.id)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(palette.safe)
                                .controlSize(.mini)

                                Button("复制该应用规则") {
                                    let fmt = RuleGenerator.detectedClientFormat(proxySource: engine.tunnelHealth.detectedProxySource)
                                    let res = RuleGenerator.generateSingleApp(
                                        format: fmt,
                                        app: app,
                                        defaultPolicy: "PROXY"
                                    )
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(res.rules, forType: .string)
                                    if fmt == .shadowrocket {
                                        appActionFeedback = "已复制「\(res.moduleName)」独立模块，粘贴到 Shadowrocket → 配置 → 模块（切勿修改主 .conf）"
                                    } else {
                                        appActionFeedback = "已复制 \(app.name) 的 \(fmt.rawValue) 规则"
                                    }
                                }
                                .controlSize(.mini)

                                Button {
                                    let prompt = AgentPromptBuilder.customAppRoutePrompt(
                                        appName: app.name,
                                        bundlePath: app.bundlePath,
                                        policyName: app.customPolicyName,
                                        countries: app.expectedCountries,
                                        domains: app.customRuleDomains,
                                        port: app.customProxyPort,
                                        health: engine.tunnelHealth
                                    )
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(prompt, forType: .string)
                                    appActionFeedback = "已复制 Agent 一键配置指令，粘贴给 Claude / Cursor 即可自动完成"
                                } label: {
                                    Label("让 Agent 全自动配好", systemImage: "sparkles")
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(palette.tunnel)
                                .controlSize(.mini)

                                Spacer()
                                Button(L10n.t(showAdvancedProbeForAppId == app.id ? "收起高级" : "高级")) {
                                    withAnimation(.easeInOut(duration: 0.15)) {
                                        showAdvancedProbeForAppId = (showAdvancedProbeForAppId == app.id) ? nil : app.id
                                    }
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(palette.tunnel)
                            }
                            if let appActionFeedback {
                                Text(L10n.t(appActionFeedback))
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(palette.safe)
                            }
                            if showAdvancedProbeForAppId == app.id {
                                HStack(spacing: 6) {
                                    TextField("探测接口", text: probeURLBinding(for: app.id))
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 10, design: .monospaced))
                                    Button("恢复默认") {
                                        var s = engine.settings
                                        if let idx = s.monitoredApps.firstIndex(where: { $0.id == app.id }) {
                                            s.monitoredApps[idx].probeURL = MonitoredAppConfig.defaultProbeURL(for: app.id, appName: app.name)
                                            engine.updateSettings(s)
                                        }
                                    }
                                    .controlSize(.mini)
                                }
                            }
                            Text(L10n.t(app.freezeOnExitIPChange
                                 ? "🔒 锁IP 已开启：同国家更换 IP 也会触发断网保护（推荐 Claude）"
                                 : "🌐 锁IP 已关闭：动态换 IP 不冻结；单端口客户端按「规则节点名」分流时，跨区应用请留空允许国家或配独立端口"))
                                .font(.system(size: 9.5))
                                .foregroundStyle(palette.textMuted)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .liquidGlassCard(cornerRadius: 9)
            }

            if let guideApp = disabledRouteGuideApp {
                VStack(alignment: .leading, spacing: 6) {
                    Text("已关闭「\(guideApp.name)」监控，但先前写入代理软件的分流规则（\(guideApp.customPolicyName.isEmpty ? guideApp.expectedCountries : guideApp.customPolicyName)）仍会生效。如需让它改走其他节点：")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("快捷换节点 / 改回默认") {
                            quickRouteTarget = QuickRouteTarget(id: guideApp.id)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.warning)
                        .controlSize(.mini)

                        if let anyProxy = RuleGenerator.detectedAnyProxyApp() {
                            Button("打开 \(anyProxy.name)") {
                                NSWorkspace.shared.openApplication(
                                    at: URL(fileURLWithPath: anyProxy.path),
                                    configuration: NSWorkspace.OpenConfiguration(),
                                    completionHandler: nil
                                )
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }

                        Spacer()
                        Button("知道了") {
                            disabledRouteGuideApp = nil
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10))
                        .foregroundStyle(palette.textMuted)
                    }
                }
                .padding(9)
                .liquidGlassCard(accent: palette.warning, tint: palette.warning.opacity(0.10), cornerRadius: 9)
            }
        }
    }

    private static let priorityAppNames: [String] = [
        "Cursor", "Claude", "Antigravity", "ChatGPT", "Windsurf", "Codex", "Trae",
        "Cherry Studio", "LM Studio", "Ollama", "Zed", "Visual Studio Code", "Kiro",
        "Perplexity", "Poe", "Google Chrome", "Arc", "Brave Browser", "Brave",
        "Safari", "Warp", "iTerm", "Ghostty"
    ]

    private var filteredInstalledApps: [InstalledAppInfo] {
        let q = appSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            return installedApps.filter {
                $0.name.lowercased().contains(q) || $0.bundlePath.lowercased().contains(q)
            }
        }
        let rankMap = Dictionary(
            uniqueKeysWithValues: Self.priorityAppNames.enumerated().map { ($0.element.lowercased(), $0.offset) }
        )
        return installedApps.sorted { lhs, rhs in
            let lRank = rankMap[lhs.name.lowercased()]
            let rRank = rankMap[rhs.name.lowercased()]
            switch (lRank, rRank) {
            case let (l?, r?): return l < r
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }
    }

    private func isAppAlreadyMonitored(_ item: InstalledAppInfo) -> Bool {
        let lowerName = item.name.lowercased()
        return engine.settings.monitoredApps.contains { app in
            app.bundlePath == item.bundlePath || app.name.lowercased() == lowerName
        }
    }

    private func bundleDirectoryHint(for path: String) -> String {
        if path.hasPrefix(NSHomeDirectory()) { return "~/Applications" }
        if path.contains("/Setapp/") { return "Setapp" }
        if path.hasPrefix("/System/") { return "/System" }
        return "/Applications"
    }

    private var addAppSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("一步快配分流（可选）:")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                    Spacer()
                    Button {
                        let typedName = (appAddTab == 0 ? appSearchQuery : customName)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let targetName = typedName.isEmpty ? "目标应用" : typedName
                        let prompt = AgentPromptBuilder.customAppRoutePrompt(
                            appName: targetName,
                            policyName: quickRoutePolicy,
                            countries: quickRouteCountries,
                            port: quickRoutePort,
                            health: engine.tunnelHealth
                        )
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(prompt, forType: .string)
                        appActionFeedback = "已复制「\(targetName)」Agent 全自动配置指令，粘贴给你的 AI Agent 即可完成"
                    } label: {
                        Label("免手动 · 复制给 Agent 配", systemImage: "sparkles")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.tunnel)
                    .controlSize(.mini)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach([
                            ("默认出口", ""),
                            ("🇺🇸 美国 US", "US"),
                            ("🇯🇵 日本 JP", "JP"),
                            ("🇸🇬 新加坡 SG", "SG"),
                            ("🇬🇧 英国 UK", "UK")
                        ], id: \.1) { item in
                            let selected = quickRouteCountries == item.1
                            Button(L10n.t(item.0)) {
                                quickRouteCountries = item.1
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 9.5, weight: selected ? .semibold : .regular))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(selected ? palette.tunnel.opacity(0.22) : palette.pillBg)
                            .foregroundStyle(selected ? palette.tunnel : palette.textSecondary)
                            .clipShape(Capsule())
                        }
                    }
                }

                HStack(spacing: 6) {
                    TextField("目标节点/策略组名 (如 US-Node，可留空)", text: $quickRoutePolicy)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 10.5, design: .monospaced))
                    TextField("独立端口(0=按规则)", value: $quickRoutePort, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 10.5, design: .monospaced))
                        .frame(width: 112)
                }

                if let appActionFeedback {
                    Text(L10n.t(appActionFeedback))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(palette.safe)
                }
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill((palette.isDark ? Color.white : Color.black).opacity(0.04))
            )

            HStack(spacing: 8) {
                Picker("", selection: $appAddTab) {
                    Text("本机应用 (.app)").tag(0)
                    Text("命令行 / 自定义进程").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if appAddTab == 0 {
                    Button {
                        installedApps = ConfigStore.scanInstalledApplications()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.textSecondary)
                            .frame(width: 24, height: 22)
                            .liquidGlassPill()
                    }
                    .buttonStyle(.plain)
                    .help("重新扫描本机已安装的 .app")
                }
            }

            if appAddTab == 0 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textMuted)

                    TextField("搜索本机应用（如 Cursor、Chrome、Codex…）", text: $appSearchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))

                    if !appSearchQuery.isEmpty {
                        Button {
                            appSearchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.textMuted)
                        }
                        .buttonStyle(.plain)
                        .help("清空搜索")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5.5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(palette.isDark ? Color.black.opacity(0.24) : Color.white.opacity(0.62))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(palette.isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.10), lineWidth: 0.6)
                )

                let matches = filteredInstalledApps
                if matches.isEmpty {
                    Text("未找到匹配「\(appSearchQuery)」的本机 .app，可切换到「命令行 / 自定义进程」手动添加")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.textMuted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 16)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(matches.enumerated()), id: \.element.id) { idx, item in
                                if idx > 0 {
                                    Divider()
                                        .opacity(0.14)
                                        .padding(.leading, 36)
                                        .padding(.trailing, 8)
                                }
                                let added = isAppAlreadyMonitored(item)
                                HStack(spacing: 8) {
                                    AppIconView(bundlePath: item.bundlePath, fallbackSymbol: "app", size: 20)

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(L10n.t(item.name))
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(palette.textPrimary)
                                            .lineLimit(1)
                                        Text(L10n.t(bundleDirectoryHint(for: item.bundlePath)))
                                            .font(.system(size: 9, design: .monospaced))
                                            .foregroundStyle(palette.textMuted)
                                            .lineLimit(1)
                                    }

                                    Spacer(minLength: 4)

                                    if added {
                                        Text("已添加")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2.5)
                                            .background(palette.safe.opacity(0.15))
                                            .foregroundStyle(palette.safe)
                                            .clipShape(Capsule())
                                    } else {
                                        Button {
                                            addInstalledApp(item)
                                        } label: {
                                            HStack(spacing: 2.5) {
                                                Image(systemName: "plus")
                                                    .font(.system(size: 9, weight: .bold))
                                                Text("添加")
                                                    .font(.system(size: 10, weight: .semibold))
                                            }
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(palette.tunnel.opacity(0.18))
                                            .foregroundStyle(palette.tunnel)
                                            .clipShape(Capsule())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5.5)
                            }
                        }
                    }
                    .frame(maxHeight: 175)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(palette.isDark ? Color.black.opacity(0.18) : Color.white.opacity(0.42))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.08), lineWidth: 0.5)
                    )
                }
            } else {
                Text("适用于无 .app 安装包的终端 CLI 或后台进程（按进程名或命令行关键词匹配，多个关键词用逗号分隔）")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.textSecondary)

                HStack(spacing: 6) {
                    Text("快捷预填:")
                        .font(.system(size: 9.5))
                        .foregroundStyle(palette.textMuted)
                    ForEach([
                        ("Codex CLI", "codex"),
                        ("Gemini CLI", "gemini"),
                        ("OpenCode", "opencode")
                    ], id: \.0) { preset in
                        Button(L10n.t(preset.0)) {
                            customName = preset.0
                            customPattern = preset.1
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: .medium))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .liquidGlassPill()
                        .foregroundStyle(palette.tunnel)
                    }
                }

                HStack(spacing: 6) {
                    TextField("名称 (如 Codex)", text: $customName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                    TextField("进程关键词 (如 codex,openai)", text: $customPattern)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                    Button("新增") {
                        addCustomApp()
                    }
                    .disabled(customName.trimmingCharacters(in: .whitespaces).isEmpty || customPattern.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .padding(10)
        .liquidGlassCard(cornerRadius: 11)
    }

    private var cliMcpSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("命令行工具 (CLI)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    Text(L10n.t(isCLIInstalled ? "已安装 ~/.local/bin/ai-netguard" : "未安装软链"))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(isCLIInstalled ? palette.safe : palette.warning)
                }

                Text("支持 audit / fix / status / rules / dry-run，修改配置后状态栏 3 秒内自动热更新。")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.textSecondary)

                HStack(spacing: 8) {
                    Button(L10n.t(isCLIInstalled ? "更新 CLI 软链" : "一键安装 CLI")) {
                        switch AgentPromptBuilder.installCLI() {
                        case .success(let msg):
                            isCLIInstalled = AgentPromptBuilder.isCLIInstalled()
                            cliInstallFeedback = msg
                        case .failure(let err):
                            cliInstallFeedback = "安装失败: \(err.localizedDescription)"
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.safe)
                    .controlSize(.small)

                    Button("复制安装命令") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("\"\(AgentPromptBuilder.resolvedExecutablePath)\" install-cli", forType: .string)
                        cliInstallFeedback = "已复制 CLI 安装命令"
                    }
                    .controlSize(.small)
                }
            }
            .padding(10)
            .liquidGlassCard(cornerRadius: 11)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("MCP Server (stdio JSON-RPC)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    Text("9 个内置工具")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.tunnel)
                }

                Text("提供 setup_claude_guard、get_network_status、run_health_audit、apply_fix、undo_last_fix、generate_proxy_rules 等工具供 Claude Code / Cursor / Antigravity 直接调用。")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.textSecondary)

                HStack(spacing: 6) {
                    Button("复制 Claude Code 命令") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(AgentPromptBuilder.claudeMCPAddCommand(), forType: .string)
                        cliInstallFeedback = "已复制 `claude mcp add` 命令"
                    }
                    .controlSize(.small)

                    Button("复制 MCP JSON") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(AgentPromptBuilder.mcpJSONSnippet(), forType: .string)
                        cliInstallFeedback = "已复制 MCP JSON 配置"
                    }
                    .controlSize(.small)

                    Spacer()

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(AgentPromptBuilder.agentBootstrapPrompt(), forType: .string)
                        cliInstallFeedback = "已复制「Agent 一键配置与体检修复」提示词"
                    } label: {
                        Label("复制给 Agent 一键配置", systemImage: "sparkles")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.tunnel)
                    .controlSize(.small)
                }
            }
            .padding(10)
            .liquidGlassCard(cornerRadius: 11)

            if let cliInstallFeedback {
                Text(L10n.t(cliInstallFeedback))
                    .font(.system(size: 10))
                    .foregroundStyle(palette.safe)
            }
        }
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 11) {
                SelfAppIconView(size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("AI NetGuard")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                        Text("v\(UpdateManager.currentVersion)")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(palette.tunnel.opacity(0.14), in: Capsule())
                            .foregroundStyle(palette.tunnel)
                    }
                    Text("AI 应用代理监控与防漏工具")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
            }

            Divider().opacity(0.20)

            VStack(spacing: 6) {
                aboutActionRow(
                    title: starStore.isStarring ? "正在为你点亮 Star…" : (starStore.isStarred ? "感谢你的 Star 支持" : "在 GitHub 点个 Star"),
                    subtitle: starStore.isStarring
                        ? "正在调用本机 GitHub CLI 提交，失败将自动打开网页"
                        : (starStore.isStarred ? "已点亮 Star，感谢你的持续支持" : "开源免费，你的支持是我们持续维护的动力"),
                    customIcon: AnyView(
                        Group {
                            if starStore.isStarring {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: starStore.isStarred ? "star.fill" : "star")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(palette.warning)
                            }
                        }
                    ),
                    action: {
                        if !starStore.isStarred && !starStore.isStarring {
                            starStore.markStarredAndOpenRepo()
                        }
                    }
                )

                aboutActionRow(
                    title: "GitHub 开源仓库",
                    subtitle: "查看源码与更新记录",
                    customIcon: AnyView(GitHubIconView(size: 14)),
                    action: {
                        NSWorkspace.shared.open(UpdateManager.repoURL)
                    }
                )

                aboutActionRow(
                    title: "反馈问题与建议",
                    subtitle: nil,
                    customIcon: AnyView(
                        Image(systemName: "envelope")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.tunnel)
                    ),
                    action: {
                        showFeedbackSheet = true
                    }
                )

                aboutActionRow(
                    title: "使用指南",
                    subtitle: "安装与代理配置说明",
                    customIcon: AnyView(
                        Image(systemName: "book")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.safe)
                    ),
                    action: {
                        if let url = URL(string: "https://denszh.github.io/ai-net-guard/") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                )
            }
        }
        .padding(11)
        .liquidGlassCard(cornerRadius: 11)
    }

    private func aboutActionRow(
        title: String,
        subtitle: String? = nil,
        customIcon: AnyView,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(palette.isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
                        .frame(width: 28, height: 28)
                    customIcon
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.t(title))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(L10n.t(subtitle))
                            .font(.system(size: 10))
                            .foregroundStyle(palette.textMuted)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.textMuted)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                (palette.isDark ? Color.white : Color.black).opacity(palette.isDark ? 0.04 : 0.03),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var softwareUpdateCard: some View {
        let proxyHost: String? = engine.tunnelHealth.proxyPortOpen ? engine.tunnelHealth.detectedProxyHost : nil
        let proxyPort: Int? = engine.tunnelHealth.proxyPortOpen ? engine.tunnelHealth.detectedProxyPort : nil

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("软件更新")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Text("v\(UpdateManager.currentVersion)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.textSecondary)
                Spacer()
                updateStateBadge
            }

            Toggle("自动检查更新（每 6 小时）", isOn: Binding(
                get: { engine.settings.autoCheckUpdates },
                set: { var s = engine.settings; s.autoCheckUpdates = $0; engine.updateSettings(s) }
            ))
            .font(.system(size: 11.5))
            .foregroundStyle(palette.textPrimary)

            Toggle("后台静默下载更新（重启或退出时自动生效）", isOn: Binding(
                get: { engine.settings.autoDownloadUpdates },
                set: { var s = engine.settings; s.autoDownloadUpdates = $0; engine.updateSettings(s) }
            ))
            .font(.system(size: 11.5))
            .foregroundStyle(palette.textPrimary)
            .disabled(!engine.settings.autoCheckUpdates)

            Toggle("接收预览版更新 (Pre-release)", isOn: Binding(
                get: { engine.settings.receiveBetaUpdates },
                set: { var s = engine.settings; s.receiveBetaUpdates = $0; engine.updateSettings(s) }
            ))
            .font(.system(size: 11.5))
            .foregroundStyle(palette.textPrimary)

            if case .downloading(let progress, _) = updater.state {
                VStack(alignment: .leading, spacing: 3) {
                    ProgressView(value: progress)
                        .tint(palette.tunnel)
                    Text("正在下载安装包… \(Int((progress * 100).rounded()))%")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.tunnel)
                }
            } else if case .installing = updater.state {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在校验签名并重启应用…")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.safe)
                }
            } else if case .error(let msg) = updater.state {
                Text(L10n.t(msg))
                    .font(.system(size: 10))
                    .foregroundStyle(palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if case .readyToInstall(let release) = updater.state {
                HStack(spacing: 8) {
                    Button {
                        updater.installStagedAndRelaunch()
                    } label: {
                        Label("立即重启更新 (\(release.tagName))", systemImage: "arrow.triangle.2.circlepath.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.safe)
                    .controlSize(.small)

                    Button("更新清单") {
                        showUpdateSheet = true
                    }
                    .controlSize(.small)
                }
            } else if let release = updater.availableUpdate {
                HStack(spacing: 8) {
                    Button {
                        showUpdateSheet = true
                    } label: {
                        Label("查看更新内容并升级 (\(release.tagName))", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.tunnel)
                    .controlSize(.small)
                    .disabled(isUpdaterBusy)

                    Button("直接升级") {
                        Task {
                            await updater.downloadAndInstallUpdate(proxyHost: proxyHost, proxyPort: proxyPort)
                        }
                    }
                    .controlSize(.small)
                    .disabled(isUpdaterBusy)

                    Button("GitHub") {
                        NSWorkspace.shared.open(release.htmlURL)
                    }
                    .controlSize(.small)
                }
            } else {
                HStack(spacing: 8) {
                    Button {
                        Task {
                            await updater.checkForUpdates(
                                manual: true,
                                includePrerelease: engine.settings.receiveBetaUpdates,
                                proxyHost: proxyHost,
                                proxyPort: proxyPort
                            )
                        }
                    } label: {
                        Text(L10n.t(isUpdaterBusy ? "检查中…" : "检查更新"))
                    }
                    .controlSize(.small)
                    .disabled(isUpdaterBusy)

                    Button("更新清单") {
                        showUpdateSheet = true
                    }
                    .controlSize(.small)

                    if let checkedAt = updater.lastCheckedAt {
                        Text("上次检查 \(Self.updateTimeFormatter.string(from: checkedAt))")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(palette.textMuted)
                    }
                }
            }
        }
        .padding(10)
        .liquidGlassCard(
            accent: updater.availableUpdate != nil ? palette.tunnel : nil,
            tint: updater.availableUpdate != nil ? palette.tunnel.opacity(0.08) : nil,
            cornerRadius: 11
        )
    }

    private var isUpdaterBusy: Bool {
        switch updater.state {
        case .checking, .downloading, .installing, .readyToInstall: return true
        default: return false
        }
    }

    @ViewBuilder
    private var updateStateBadge: some View {
        switch updater.state {
        case .checking:
            Text("检查中…")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(palette.tunnel)
        case .upToDate:
            Text("已是最新 ✓")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.safe)
        case .available(let rel):
            Text("新版本 \(rel.tagName)")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(palette.tunnel.opacity(0.20))
                .foregroundStyle(palette.tunnel)
                .clipShape(Capsule())
        case .downloading(let pct, _):
            Text("\(Int((pct * 100).rounded()))%")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(palette.tunnel)
        case .readyToInstall(let rel):
            Text("已就绪 \(rel.tagName)")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(palette.safe.opacity(0.20))
                .foregroundStyle(palette.safe)
                .clipShape(Capsule())
        case .installing:
            Text("安装中…")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(palette.safe)
        case .error:
            Text("检查失败")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(palette.danger)
        case .idle:
            EmptyView()
        }
    }

    private static let updateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private var behaviorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("采样频率")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Picker("", selection: Binding(
                    get: { engine.settings.refreshIntervalSeconds },
                    set: { var s = engine.settings; s.refreshIntervalSeconds = $0; engine.updateSettings(s) }
                )) {
                    Text("2s").tag(2.0)
                    Text("3s").tag(3.0)
                    Text("5s").tag(5.0)
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
            }

            Toggle("直连或异常时发送系统通知", isOn: Binding(
                get: { engine.settings.enableLeakNotifications },
                set: { var s = engine.settings; s.enableLeakNotifications = $0; engine.updateSettings(s) }
            ))
            .font(.system(size: 11.5))
            .foregroundStyle(palette.textPrimary)

            Toggle("开机自动启动", isOn: Binding(
                get: { launchAtLogin },
                set: { newVal in
                    launchAtLogin = newVal
                    ConfigStore.setLaunchAtLogin(newVal)
                }
            ))
            .font(.system(size: 11.5))
            .foregroundStyle(palette.textPrimary)

            Divider().opacity(0.2)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("配置向导")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                    Text("引导完成代理检测、住宅 IP 与分流规则")
                        .font(.system(size: 10))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
                Button("打开向导") {
                    OnboardingWindowController.shared.show(engine: engine, initialStep: .scan)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.tunnel)
                .controlSize(.small)
            }

            Divider().opacity(0.2)

            HStack {
                Text("统计缓存（近 30 天）")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSecondary)
                Spacer()
                Button(L10n.t(statsClearedFeedback ? "已清空" : "清空数据")) {
                    engine.resetStats()
                    statsClearedFeedback = true
                }
                .controlSize(.small)
            }
        }
        .padding(10)
        .liquidGlassCard(cornerRadius: 11)
    }

    private func geoCountriesBinding(for appId: String) -> Binding<String> {
        Binding(
            get: { engine.settings.monitoredApps.first(where: { $0.id == appId })?.expectedCountries ?? "" },
            set: { val in
                var s = engine.settings
                if let idx = s.monitoredApps.firstIndex(where: { $0.id == appId }) {
                    s.monitoredApps[idx].expectedCountries = val.uppercased()
                    engine.updateSettings(s)
                }
            }
        )
    }

    private func geoIPPrefixBinding(for appId: String) -> Binding<String> {
        Binding(
            get: { engine.settings.monitoredApps.first(where: { $0.id == appId })?.expectedIPPrefix ?? "" },
            set: { val in
                var s = engine.settings
                if let idx = s.monitoredApps.firstIndex(where: { $0.id == appId }) {
                    s.monitoredApps[idx].expectedIPPrefix = val
                    engine.updateSettings(s)
                }
            }
        )
    }

    private func probeURLBinding(for appId: String) -> Binding<String> {
        Binding(
            get: { engine.settings.monitoredApps.first(where: { $0.id == appId })?.probeURL ?? "" },
            set: { val in
                var s = engine.settings
                if let idx = s.monitoredApps.firstIndex(where: { $0.id == appId }) {
                    s.monitoredApps[idx].probeURL = val
                    engine.updateSettings(s)
                }
            }
        )
    }

    private func customProxyHostBinding(for appId: String) -> Binding<String> {
        Binding(
            get: { engine.settings.monitoredApps.first(where: { $0.id == appId })?.customProxyHost ?? "" },
            set: { val in
                var s = engine.settings
                if let idx = s.monitoredApps.firstIndex(where: { $0.id == appId }) {
                    s.monitoredApps[idx].customProxyHost = val
                    engine.updateSettings(s)
                }
            }
        )
    }

    private func customProxyPortBinding(for appId: String) -> Binding<Int> {
        Binding(
            get: { engine.settings.monitoredApps.first(where: { $0.id == appId })?.customProxyPort ?? 0 },
            set: { val in
                var s = engine.settings
                if let idx = s.monitoredApps.firstIndex(where: { $0.id == appId }) {
                    s.monitoredApps[idx].customProxyPort = max(0, val)
                    engine.updateSettings(s)
                }
            }
        )
    }

    private func customPolicyNameBinding(for appId: String) -> Binding<String> {
        Binding(
            get: { engine.settings.monitoredApps.first(where: { $0.id == appId })?.customPolicyName ?? "" },
            set: { val in
                var s = engine.settings
                if let idx = s.monitoredApps.firstIndex(where: { $0.id == appId }) {
                    s.monitoredApps[idx].customPolicyName = val
                    engine.updateSettings(s)
                }
            }
        )
    }

    private func customDomainsBinding(for appId: String) -> Binding<String> {
        Binding(
            get: { engine.settings.monitoredApps.first(where: { $0.id == appId })?.customRuleDomains.joined(separator: ", ") ?? "" },
            set: { val in
                var s = engine.settings
                if let idx = s.monitoredApps.firstIndex(where: { $0.id == appId }) {
                    s.monitoredApps[idx].customRuleDomains = val
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                        .filter { !$0.isEmpty }
                    engine.updateSettings(s)
                }
            }
        )
    }

    private func togglePriority(appId: String) {
        var s = engine.settings
        if let idx = s.monitoredApps.firstIndex(where: { $0.id == appId }) {
            s.monitoredApps[idx].isPriority.toggle()
            engine.updateSettings(s)
        }
    }

    private func toggleKillSwitch(appId: String) {
        var s = engine.settings
        if let idx = s.monitoredApps.firstIndex(where: { $0.id == appId }) {
            s.monitoredApps[idx].protectWithKillSwitch.toggle()
            engine.updateSettings(s)
        }
    }

    private func toggleRequireExplicitProxy(appId: String) {
        var s = engine.settings
        if let idx = s.monitoredApps.firstIndex(where: { $0.id == appId }) {
            s.monitoredApps[idx].requireExplicitProxy.toggle()
            engine.updateSettings(s)
        }
    }

    private func toggleFreezeOnExitIPChange(appId: String) {
        var s = engine.settings
        if let idx = s.monitoredApps.firstIndex(where: { $0.id == appId }) {
            s.monitoredApps[idx].freezeOnExitIPChange.toggle()
            engine.updateSettings(s)
        }
    }

    private func setAppEnabled(appId: String, enabled: Bool) {
        var s = engine.settings
        if let idx = s.monitoredApps.firstIndex(where: { $0.id == appId }) {
            let app = s.monitoredApps[idx]
            s.monitoredApps[idx].enabled = enabled
            engine.updateSettings(s)
            if !enabled && (app.hasGeoFenceRule || app.hasCustomProxy || !app.customPolicyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                disabledRouteGuideApp = app
            } else if enabled && disabledRouteGuideApp?.id == appId {
                disabledRouteGuideApp = nil
            }
        }
    }

    private func removeApp(appId: String) {
        var s = engine.settings
        s.monitoredApps.removeAll { $0.id == appId }
        engine.updateSettings(s)
    }

    private func makeNewMonitoredApp(
        id: String,
        name: String,
        bundlePath: String?,
        processPatterns: [String],
        iconSymbol: String
    ) -> MonitoredAppConfig {
        let trimmedPolicy = quickRoutePolicy.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCountries = quickRouteCountries.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let hasQuickRoute = !trimmedPolicy.isEmpty || !trimmedCountries.isEmpty || quickRoutePort > 0
        return MonitoredAppConfig(
            id: id,
            name: name,
            bundlePath: bundlePath,
            processPatterns: processPatterns,
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            protectWithKillSwitch: hasQuickRoute,
            freezeOnExitIPChange: false,
            iconSymbol: iconSymbol,
            expectedCountries: trimmedCountries,
            probeURL: MonitoredAppConfig.defaultProbeURL(for: id, appName: name),
            customProxyHost: quickRoutePort > 0 ? "127.0.0.1" : "",
            customProxyPort: max(0, quickRoutePort),
            customPolicyName: trimmedPolicy,
            customRuleDomains: MonitoredAppConfig.suggestedRuleDomains(forAppName: name, id: id)
        )
    }

    private func addInstalledApp(_ app: InstalledAppInfo) {
        var s = engine.settings
        guard !s.monitoredApps.contains(where: { $0.bundlePath == app.bundlePath }) else {
            return
        }
        let inferredId = MonitoredAppConfig.inferAppId(from: app.name, existingIds: Set(s.monitoredApps.map(\.id)))
        let newCfg = makeNewMonitoredApp(
            id: inferredId,
            name: app.name,
            bundlePath: app.bundlePath,
            processPatterns: MonitoredAppConfig.defaultProcessPatterns(forAppName: app.name, id: inferredId, bundlePath: app.bundlePath),
            iconSymbol: "app.badge.checkmark"
        )
        s.monitoredApps.append(newCfg)
        engine.updateSettings(s)
        expandedGeoAppId = newCfg.id
        appActionFeedback = (newCfg.hasGeoFenceRule || newCfg.hasCustomProxy || !newCfg.customPolicyName.isEmpty)
            ? "已添加 \(app.name) 并应用分流配置，可直接复制规则或交给 Agent 自动生效"
            : "已添加 \(app.name) 至监控列表"
    }

    private func addCustomApp() {
        let name = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = customPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !pattern.isEmpty else { return }
        var s = engine.settings
        let inferredId = MonitoredAppConfig.inferAppId(from: name, existingIds: Set(s.monitoredApps.map(\.id)))
        let patterns = pattern.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let newCfg = makeNewMonitoredApp(
            id: inferredId,
            name: name,
            bundlePath: nil,
            processPatterns: patterns,
            iconSymbol: "terminal"
        )
        s.monitoredApps.append(newCfg)
        engine.updateSettings(s)
        expandedGeoAppId = newCfg.id
        appActionFeedback = (newCfg.hasGeoFenceRule || newCfg.hasCustomProxy || !newCfg.customPolicyName.isEmpty)
            ? "已添加 \(name) 并应用分流配置，可直接复制规则或交给 Agent 自动生效"
            : "已添加 \(name) 至监控列表"
        customName = ""
        customPattern = ""
    }
}
