import AppKit
import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable {
    case statusBar = "状态栏"
    case appearance = "外观布局"
    case killSwitch = "断网保护"
    case proxy = "代理出口"
    case apps = "监控应用"
    case cliMcp = "CLI / MCP"
    case general = "通用数据"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .statusBar: return "globe"
        case .appearance: return "sparkles"
        case .killSwitch: return "lock.shield"
        case .proxy: return "network"
        case .apps: return "square.grid.2x2"
        case .cliMcp: return "terminal"
        case .general: return "gearshape"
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
        .background(PopoverBackdrop().ignoresSafeArea())
        .environment(\.appPalette, palette)
        .preferredColorScheme(engine.settings.themeMode.preferredScheme)
    }

    // MARK: - Magpie & Syrtis Left Sidebar Layout
    private var sidebarLayout: some View {
        HStack(spacing: 0) {
            List(SettingsSection.allCases, selection: $router.selectedSection) { sec in
                Label(sec.rawValue, systemImage: sec.icon)
                    .font(.system(size: 12.5))
                    .tag(sec)
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Text("AI NetGuard")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
            }
            .frame(width: 168)

            Divider().ignoresSafeArea(edges: .top)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(router.selectedSection.rawValue)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)

                    SettingsSectionsContent(onlySection: router.selectedSection)
                        .environmentObject(engine)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: 660, height: 520)
    }

    // MARK: - Single Column Layout
    private var singleColumnLayout: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(nsImage: MenuBarIconRenderer.image(frameIndex: 2, isAlert: false))
                    .renderingMode(.template)
                    .foregroundStyle(palette.textPrimary)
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
        .frame(width: 480, height: 580)
    }
}

struct SettingsSectionsContent: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.appPalette) private var palette
    let onlySection: SettingsSection?

    @State private var installedApps: [InstalledAppInfo] = ConfigStore.scanInstalledApplications()
    @State private var selectedInstalledPath: String = ""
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if onlySection == nil || onlySection == .statusBar {
                menuBarStyleSection.id(SettingsSection.statusBar)
            }
            if onlySection == nil || onlySection == .appearance {
                appearanceSection.id(SettingsSection.appearance)
            }
            if onlySection == nil || onlySection == .killSwitch {
                killSwitchSection.id(SettingsSection.killSwitch)
            }
            if onlySection == nil || onlySection == .proxy {
                proxyAndVerificationSection.id(SettingsSection.proxy)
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
                        frameIndex: engine.settings.menuBarDisplayMode.isAnimated ? engine.globeFrameIndex : 2,
                        isAlert: false
                    ))
                    .renderingMode(.template)
                    if !engine.menuBarLabelText.isEmpty {
                        Text(engine.menuBarLabelText)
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
                            Text(mode.displayName)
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
            VStack(alignment: .leading, spacing: 5) {
                Text("设置页布局")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)

                Picker("", selection: Binding(
                    get: { engine.settings.settingsLayout },
                    set: { var s = engine.settings; s.settingsLayout = $0; engine.updateSettings(s) }
                )) {
                    ForEach(SettingsLayoutStyle.allCases) { style in
                        Text(style.displayName).tag(style)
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
                        Text(mode.displayName).tag(mode)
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
                            Text(act.displayName)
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
                Text("Claude CLI 代理死绑")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                let isBound = engine.tunnelHealth.claudeSettingsBound
                Button(isBound ? "解除死绑" : "一键死绑") {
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
                Text(msg)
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
                Text("\(engine.tunnelHealth.detectedProxySource) · \(engine.tunnelHealth.detectedProxyHost):\(engine.tunnelHealth.detectedProxyPort)")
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
                    TextField("JP", text: Binding(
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
            Text("⭐ 置顶 · 🛡️ 断网保护 · 🌍 围栏 · 锁IP · 严检")
                .font(.system(size: 10))
                .foregroundStyle(palette.textSecondary)

            ForEach(engine.settings.monitoredApps) { app in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        AppIconView(bundlePath: app.bundlePath, fallbackSymbol: app.iconSymbol, size: 20)

                        Text(app.name)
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
                            Image(systemName: app.isPriority ? "star.fill" : "star")
                                .font(.system(size: 11))
                                .foregroundStyle(app.isPriority ? palette.warning : palette.textMuted)
                        }
                        .buttonStyle(.plain)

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
                                Text("自动探测出口已内置（无需手动填写）")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(palette.textMuted)
                                Spacer()
                                Button(showAdvancedProbeForAppId == app.id ? "收起高级" : "高级") {
                                    withAnimation(.easeInOut(duration: 0.15)) {
                                        showAdvancedProbeForAppId = (showAdvancedProbeForAppId == app.id) ? nil : app.id
                                    }
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(palette.tunnel)
                            }
                            if showAdvancedProbeForAppId == app.id {
                                HStack(spacing: 6) {
                                    TextField("探测接口", text: probeURLBinding(for: app.id))
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 10, design: .monospaced))
                                    Button("恢复默认") {
                                        var s = engine.settings
                                        if let idx = s.monitoredApps.firstIndex(where: { $0.id == app.id }) {
                                            s.monitoredApps[idx].probeURL = MonitoredAppConfig.defaultProbeURL(for: app.id)
                                            engine.updateSettings(s)
                                        }
                                    }
                                    .controlSize(.mini)
                                }
                            }
                            Text(app.freezeOnExitIPChange
                                 ? "🔒 锁IP 已开启：同国家更换 IP 也会触发断网保护（推荐 Claude）"
                                 : "🌐 锁IP 已关闭：动态换 IP 不冻结；单端口客户端按「规则节点名」分流时，跨区应用请留空允许国家或配独立端口")
                                .font(.system(size: 9.5))
                                .foregroundStyle(palette.textMuted)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .liquidGlassCard(cornerRadius: 9)
            }
        }
    }

    private var addAppSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Picker("本机应用", selection: $selectedInstalledPath) {
                    Text("选择本机 .app ...").tag("")
                    ForEach(installedApps) { item in
                        Text(item.name).tag(item.bundlePath)
                    }
                }
                .labelsHidden()

                Button("添加") {
                    addSelectedInstalledApp()
                }
                .disabled(selectedInstalledPath.isEmpty)
            }

            HStack(spacing: 6) {
                TextField("名称 (如 Codex)", text: $customName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                TextField("进程关键词", text: $customPattern)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                Button("新增") {
                    addCustomApp()
                }
                .disabled(customName.trimmingCharacters(in: .whitespaces).isEmpty || customPattern.trimmingCharacters(in: .whitespaces).isEmpty)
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
                    Text(isCLIInstalled ? "已安装 ~/.local/bin/ai-netguard" : "未安装软链")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(isCLIInstalled ? palette.safe : palette.warning)
                }

                Text("支持 audit / fix / status / rules / dry-run，修改配置后状态栏 3 秒内自动热更新。")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.textSecondary)

                HStack(spacing: 8) {
                    Button(isCLIInstalled ? "更新 CLI 软链" : "一键安装 CLI") {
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
                Text(cliInstallFeedback)
                    .font(.system(size: 10))
                    .foregroundStyle(palette.safe)
            }
        }
    }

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

            HStack {
                Text("统计缓存（近 30 天）")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSecondary)
                Spacer()
                Button(statsClearedFeedback ? "已清空" : "清空数据") {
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
            s.monitoredApps[idx].enabled = enabled
            engine.updateSettings(s)
        }
    }

    private func removeApp(appId: String) {
        var s = engine.settings
        s.monitoredApps.removeAll { $0.id == appId }
        engine.updateSettings(s)
    }

    private func addSelectedInstalledApp() {
        guard let app = installedApps.first(where: { $0.bundlePath == selectedInstalledPath }) else { return }
        var s = engine.settings
        guard !s.monitoredApps.contains(where: { $0.bundlePath == app.bundlePath }) else {
            selectedInstalledPath = ""
            return
        }
        let newCfg = MonitoredAppConfig(
            id: UUID().uuidString,
            name: app.name,
            bundlePath: app.bundlePath,
            processPatterns: [app.bundlePath],
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            protectWithKillSwitch: false,
            iconSymbol: "app.badge.checkmark"
        )
        s.monitoredApps.append(newCfg)
        engine.updateSettings(s)
        selectedInstalledPath = ""
    }

    private func addCustomApp() {
        let name = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = customPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !pattern.isEmpty else { return }
        var s = engine.settings
        let newCfg = MonitoredAppConfig(
            id: UUID().uuidString,
            name: name,
            bundlePath: nil,
            processPatterns: pattern.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) },
            enabled: true,
            isPriority: false,
            requireExplicitProxy: false,
            protectWithKillSwitch: false,
            iconSymbol: "terminal"
        )
        s.monitoredApps.append(newCfg)
        engine.updateSettings(s)
        customName = ""
        customPattern = ""
    }
}
