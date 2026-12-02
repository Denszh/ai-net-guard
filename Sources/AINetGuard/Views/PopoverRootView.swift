import AppKit
import SwiftUI

enum PopoverTab: String, CaseIterable, Identifiable {
    case overview = "看板"
    case stats = "统计"
    case connections = "会话"
    case tools = "工具"
    case alerts = "告警"

    var id: String { rawValue }
}

struct PopoverRootView: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.colorScheme) private var systemColorScheme
    @ObservedObject private var updater = UpdateManager.shared
    @Namespace private var tabThumbNamespace
    @State private var selectedTab: PopoverTab = .overview
    @State private var filterAppId: String? = nil
    @State private var filterOnlyAnomalies: Bool = false
    @State private var showHelpGlossary: Bool = false

    private var palette: AppPalette {
        AppPalette.resolve(mode: engine.settings.themeMode, systemScheme: systemColorScheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            PanelDivider()
            tabPicker
            PanelDivider()

            Group {
                switch selectedTab {
                case .overview:
                    OverviewTabView(
                        onJumpToConnections: { appId in
                            filterAppId = appId
                            filterOnlyAnomalies = false
                            selectedTab = .connections
                        },
                        onJumpToTools: {
                            selectedTab = .tools
                        }
                    )
                case .stats:
                    StatsTabView()
                case .connections:
                    ConnectionsTabView(selectedAppId: $filterAppId, onlyAnomalies: $filterOnlyAnomalies)
                case .tools:
                    ToolsTabView(
                        onOpenSettings: { section in
                            openSettingsWindow(section: section)
                        },
                        onJumpToLeakSessions: {
                            filterAppId = nil
                            filterOnlyAnomalies = true
                            selectedTab = .connections
                        }
                    )
                case .alerts:
                    AlertsTabView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeOut(duration: 0.16), value: selectedTab)

            PanelDivider()
            footerBar
        }
        .frame(width: GlassPanelStyle.width, height: GlassPanelStyle.height)
        .background(PopoverBackdrop().ignoresSafeArea())
        .environment(\.appPalette, palette)
        .preferredColorScheme(engine.settings.themeMode.preferredScheme)
    }

    private func openSettingsWindow(section: SettingsSection? = nil) {
        SettingsWindowController.shared.showFromPopover(engine: engine, section: section)
    }

    private var headerBar: some View {
        HStack(spacing: 9) {
            HStack(spacing: 8) {
                SelfAppIconView(
                    size: 28,
                    isAlert: engine.overallStatus == .leak || !engine.frozenApps.isEmpty
                )

                VStack(alignment: .leading, spacing: 1.5) {
                    Text("AI NetGuard")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    HStack(spacing: 4) {
                        if let proxyPath = engine.tunnelHealth.detectedProxyAppPath ?? (engine.tunnelHealth.detectedProxyAppName.flatMap { SystemCollectors.resolveProxyAppPath(forName: $0) }) {
                            AppIconView(
                                bundlePath: proxyPath,
                                fallbackSymbol: "network",
                                size: 13,
                                appNameHint: engine.tunnelHealth.detectedProxyAppName
                            )
                        }
                        Text(engine.tunnelHealth.detectedProxySource)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer()

            if engine.overallStatus != .leak && engine.isKillSwitchPaused {
                StatusBadge(
                    text: "已暂停 \(engine.killSwitchPauseRemainingText ?? "")",
                    color: palette.warning,
                    filled: true
                )
            } else {
                StatusBadge(
                    text: engine.overallStatus.title,
                    color: palette.color(for: engine.overallStatus),
                    filled: true
                )
            }

            Button {
                showHelpGlossary.toggle()
            } label: {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
            }
            .buttonStyle(.borderless)
            .help("新手引导与界面名词白话说明")
            .popover(isPresented: $showHelpGlossary, arrowEdge: .bottom) {
                HelpGlossaryPopoverView(onReopenOnboarding: {
                    showHelpGlossary = false
                    selectedTab = .overview
                })
                .environment(\.appPalette, palette)
            }

            Button {
                DashboardWindowController.shared.showFromPopover(engine: engine)
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
            }
            .buttonStyle(.borderless)
            .help("打开独立大看板窗口")

            Button {
                engine.isPanelPinned.toggle()
            } label: {
                Image(systemName: engine.isPanelPinned ? "pin.fill" : "pin")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(engine.isPanelPinned ? palette.tunnel : palette.textSecondary)
            }
            .buttonStyle(.borderless)
            .help(engine.isPanelPinned ? "取消固定（恢复点外部自动关闭）" : "钉住浮窗（截图或对照设置时不自动隐藏）")

            Button {
                Task {
                    await engine.refreshSample()
                    await engine.runSlowDiagnostics()
                }
            } label: {
                Image(systemName: engine.isProbing ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
            }
            .buttonStyle(.borderless)
            .help("刷新状态与出口（上次更新 \(Self.timeFormatter.string(from: engine.lastUpdated))）")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var tabPicker: some View {
        HStack(spacing: 4) {
            ForEach(PopoverTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    selectedTab = tab
                } label: {
                    HStack(spacing: 4) {
                        Text(tab.rawValue)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                        if tab == .alerts && !engine.alerts.isEmpty {
                            Text("\(engine.alerts.count)")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(palette.danger)
                                .foregroundColor(.white)
                                .clipShape(Capsule())
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(palette.isDark ? Color.white.opacity(0.18) : Color.white.opacity(0.76))
                                .shadow(color: Color.black.opacity(palette.isDark ? 0.22 : 0.08), radius: 2, y: 0.5)
                                .matchedGeometryEffect(id: "tabThumb", in: tabThumbNamespace)
                        }
                    }
                    .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .animation(.snappy(duration: GlassPanelStyle.selectionSlide), value: selectedTab)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var activeProxyHost: String? {
        engine.tunnelHealth.proxyPortOpen ? engine.tunnelHealth.detectedProxyHost : nil
    }

    private var activeProxyPort: Int? {
        engine.tunnelHealth.proxyPortOpen ? engine.tunnelHealth.detectedProxyPort : nil
    }

    private var footerTunnelsHelpText: String {
        let tunnelDesc = engine.tunnelHealth.activeTunnels
            .map { "\($0.label):\($0.interface)" }
            .joined(separator: ", ")
        let timeStr = Self.timeFormatter.string(from: engine.lastUpdated)
        if tunnelDesc.isEmpty {
            return "代理:\(engine.tunnelHealth.detectedProxyPort) · 上次刷新 \(timeStr)"
        }
        return "代理:\(engine.tunnelHealth.detectedProxyPort) · 隧道: \(tunnelDesc) · 上次刷新 \(timeStr)"
    }

    private var footerBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                TunnelPill(
                    label: "代理:\(engine.tunnelHealth.detectedProxyPort)",
                    active: engine.tunnelHealth.proxyPortOpen,
                    iconPath: engine.tunnelHealth.detectedProxyAppPath,
                    appNameHint: engine.tunnelHealth.detectedProxyAppName
                )
                .fixedSize(horizontal: true, vertical: false)

                ForEach(engine.tunnelHealth.activeTunnels.prefix(1)) { tunnel in
                    TunnelPill(label: "\(tunnel.label):\(tunnel.interface)", active: true)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .help(footerTunnelsHelpText)

            Spacer(minLength: 6)

            HStack(spacing: 6) {
                footerUpdateButton

                Button {
                    openSettingsWindow()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .frame(width: 28, height: 24)
                        .background(footerNeutralButtonBackground)
                        .overlay(footerNeutralButtonBorder)
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help("打开设置")

                Button {
                    engine.resumeAllFrozenApps()
                    engine.flushStats()
                    NSApplication.shared.terminate(nil)
                } label: {
                    Text("退出")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .foregroundStyle(palette.textPrimary)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(footerNeutralButtonBackground)
                        .overlay(footerNeutralButtonBorder)
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help("退出 AI NetGuard")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private var footerUpdateButton: some View {
        switch updater.state {
        case .available(let release):
            Button {
                Task {
                    await updater.downloadAndInstallUpdate(
                        proxyHost: activeProxyHost,
                        proxyPort: activeProxyPort
                    )
                }
            } label: {
                HStack(spacing: 4.5) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text("更新 \(release.version)")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(footerBlueButtonBackground(progress: nil))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.7)
                )
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .help("发现新版本 \(release.tagName) — 点击一键下载并重启更新（右键查看详情）")
            .contextMenu {
                Button("查看更新日志（设置）") {
                    openSettingsWindow(section: .general)
                }
                Button("在 GitHub 查看") {
                    NSWorkspace.shared.open(release.htmlURL)
                }
            }

        case .downloading(let progress, _):
            Button {} label: {
                HStack(spacing: 4.5) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text("更新 \(Int(progress * 100))%")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(footerBlueButtonBackground(progress: progress))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.7)
                )
            }
            .buttonStyle(.plain)
            .disabled(true)
            .fixedSize(horizontal: true, vertical: false)

        case .installing:
            Button {} label: {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white)
                    Text("安装中...")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(footerBlueButtonBackground(progress: nil))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.7)
                )
            }
            .buttonStyle(.plain)
            .disabled(true)
            .fixedSize(horizontal: true, vertical: false)

        case .checking:
            Button {} label: {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("检查中")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(palette.textSecondary)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(footerNeutralButtonBackground)
                .overlay(footerNeutralButtonBorder)
            }
            .buttonStyle(.plain)
            .disabled(true)
            .fixedSize(horizontal: true, vertical: false)

        case .upToDate:
            Button {
                Task {
                    await updater.checkForUpdates(
                        manual: true,
                        includePrerelease: engine.settings.receiveBetaUpdates,
                        proxyHost: activeProxyHost,
                        proxyPort: activeProxyPort
                    )
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.safe)
                    Text("已最新")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .foregroundStyle(palette.textPrimary)
                }
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(footerNeutralButtonBackground)
                .overlay(footerNeutralButtonBorder)
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .help("当前已是最新版本 v\(UpdateManager.currentVersion) — 点击重新检查")

        case .error(let msg):
            Button {
                Task {
                    if updater.availableUpdate != nil {
                        await updater.downloadAndInstallUpdate(
                            proxyHost: activeProxyHost,
                            proxyPort: activeProxyPort
                        )
                    } else {
                        await updater.checkForUpdates(
                            manual: true,
                            includePrerelease: engine.settings.receiveBetaUpdates,
                            proxyHost: activeProxyHost,
                            proxyPort: activeProxyPort
                        )
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.arrow.circlepath")
                        .font(.system(size: 11, weight: .medium))
                    Text("重试更新")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(palette.danger)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(palette.danger.opacity(0.18))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(palette.danger.opacity(0.45), lineWidth: 0.7)
                )
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .help("更新失败：\(msg) — 点击重试")

        case .idle:
            Button {
                Task {
                    await updater.checkForUpdates(
                        manual: true,
                        includePrerelease: engine.settings.receiveBetaUpdates,
                        proxyHost: activeProxyHost,
                        proxyPort: activeProxyPort
                    )
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 11, weight: .medium))
                    Text("检查更新")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(footerNeutralButtonBackground)
                .overlay(footerNeutralButtonBorder)
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .help("检查 GitHub Releases 更新（当前 v\(UpdateManager.currentVersion)）")
        }
    }

    private var footerNeutralButtonBackground: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(palette.isDark ? Color.white.opacity(0.13) : Color.white.opacity(0.68))
    }

    private var footerNeutralButtonBorder: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(palette.isDark ? Color.white.opacity(0.20) : Color.black.opacity(0.14), lineWidth: 0.7)
    }

    private func footerBlueButtonBackground(progress: Double?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return ZStack(alignment: .leading) {
            shape.fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.039, green: 0.518, blue: 1.0),
                        Color(red: 0.0, green: 0.400, blue: 0.902)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            if let progress {
                GeometryReader { geo in
                    Rectangle()
                        .fill(Color.white.opacity(0.22))
                        .frame(width: geo.size.width * min(max(progress, 0), 1))
                }
                .clipShape(shape)
            }
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

struct StatusBadge: View {
    @Environment(\.appPalette) private var palette
    let text: String
    let color: Color
    var filled: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 10, weight: .semibold))
        }
        .padding(.horizontal, 7.5)
        .padding(.vertical, 3)
        .background(
            ZStack {
                Capsule()
                    .fill(palette.isDark ? Color.black.opacity(0.38) : Color.white.opacity(0.78))
                Capsule()
                    .fill(color.opacity(filled ? 0.18 : 0.12))
            }
        )
        .overlay(
            Capsule()
                .strokeBorder(color.opacity(0.50), lineWidth: 0.7)
        )
        .foregroundStyle(color)
        .clipShape(Capsule())
    }
}

struct TunnelPill: View {
    @Environment(\.appPalette) private var palette
    let label: String
    let active: Bool
    var iconPath: String? = nil
    var appNameHint: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let iconPath {
                AppIconView(bundlePath: iconPath, fallbackSymbol: "network", size: 12, appNameHint: appNameHint)
            }
            Circle()
                .fill(active ? palette.safe : palette.textMuted.opacity(0.5))
                .frame(width: 5, height: 5)
            Text(label)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(palette.textPrimary)
        }
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2.5)
        .background(palette.isDark ? Color.white.opacity(0.13) : Color.white.opacity(0.55), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(palette.isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.10), lineWidth: 0.5)
        )
    }
}
