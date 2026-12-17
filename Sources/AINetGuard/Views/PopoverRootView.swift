import AppKit
import SwiftUI

enum PopoverTab: String, CaseIterable, Identifiable {
    case overview = "看板"
    case tools = "工具"
    case stats = "统计"
    case connections = "会话"
    case alerts = "告警"

    var id: String { rawValue }
}

struct PopoverRootView: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.colorScheme) private var systemColorScheme
    @ObservedObject private var updater = UpdateManager.shared
    @ObservedObject private var starStore = StarPromptStore.shared
    @Namespace private var tabThumbNamespace
    @State private var selectedTab: PopoverTab = .overview
    @State private var filterAppId: String? = nil
    @State private var filterOnlyAnomalies: Bool = false
    @State private var showHelpGlossary: Bool = false
    @State private var showUpdateSheet: Bool = false
    @State private var showFeedbackSheet: Bool = false

    private var palette: AppPalette {
        AppPalette.resolve(mode: engine.settings.themeMode, systemScheme: systemColorScheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            PanelDivider()
            tabPicker
            PanelDivider()

            ZStack {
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
                .id(selectedTab)
                .transition(.opacity)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .animation(AppMotion.tabFade, value: selectedTab)

            PanelDivider()
            footerBar
        }
        .frame(
            minWidth: GlassPanelStyle.minWidth,
            maxWidth: .infinity,
            minHeight: GlassPanelStyle.minHeight,
            maxHeight: .infinity
        )
        .background(PopoverBackdrop().ignoresSafeArea())
        .environment(\.appPalette, palette)
        .environment(\.glassTint, engine.settings.glassTint)
        .preferredColorScheme(engine.settings.themeMode.preferredScheme)
        .sheet(isPresented: $showUpdateSheet) {
            UpdateChangelogSheet(
                activeProxyHost: activeProxyHost,
                activeProxyPort: activeProxyPort,
                compact: true,
                onDismiss: { showUpdateSheet = false }
            )
            .environmentObject(engine)
            .environment(\.appPalette, palette)
            .environment(\.glassTint, engine.settings.glassTint)
        }
        .sheet(isPresented: $showFeedbackSheet) {
            IssueFeedbackSheet(onDismiss: { showFeedbackSheet = false })
                .environmentObject(engine)
                .environment(\.appPalette, palette)
                .environment(\.glassTint, engine.settings.glassTint)
        }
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
                        Text(L10n.t(engine.tunnelHealth.detectedProxySource))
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
                OnboardingWindowController.shared.showFromPopover(engine: engine, initialStep: .scan)
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("向导")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(palette.tunnel)
                .padding(.horizontal, 7.5)
                .padding(.vertical, 3.5)
                .liquidGlassPill(tint: palette.tunnel.opacity(0.14))
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .help("打开 5 步配置向导")

            Button {
                showHelpGlossary.toggle()
            } label: {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
            }
            .buttonStyle(.borderless)
            .help("名词说明与帮助")
            .popover(isPresented: $showHelpGlossary, arrowEdge: .bottom) {
                HelpGlossaryPopoverView(
                    onReopenOnboarding: {
                        showHelpGlossary = false
                        OnboardingWindowController.shared.showFromPopover(engine: engine, initialStep: .scan)
                    },
                    onOpenAbout: {
                        showHelpGlossary = false
                        openSettingsWindow(section: .about)
                    },
                    onOpenFeedback: {
                        showHelpGlossary = false
                        showFeedbackSheet = true
                    }
                )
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
                        Text(L10n.t(tab.rawValue))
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
        .animation(AppMotion.snappy, value: selectedTab)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var activeProxyHost: String? {
        engine.tunnelHealth.proxyPortOpen ? engine.tunnelHealth.detectedProxyHost : nil
    }

    private var activeProxyPort: Int? {
        engine.tunnelHealth.proxyPortOpen ? engine.tunnelHealth.detectedProxyPort : nil
    }

    private var footerBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Button {
                    NSWorkspace.shared.open(UpdateManager.repoURL)
                } label: {
                    GitHubIconView(size: 12)
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 28, height: 24)
                        .background(footerNeutralButtonBackground)
                        .overlay(footerNeutralButtonBorder)
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help("打开 GitHub 开源仓库")

                Button {
                    showFeedbackSheet = true
                } label: {
                    Image(systemName: "envelope")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 28, height: 24)
                        .background(footerNeutralButtonBackground)
                        .overlay(footerNeutralButtonBorder)
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help("反馈问题与建议")

                if !starStore.isStarred || starStore.isStarring || starStore.justStarred {
                    Button {
                        starStore.markStarredAndOpenRepo()
                    } label: {
                        HStack(spacing: 4) {
                            if starStore.isStarring {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: starStore.isStarred ? "star.fill" : "star")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(palette.warning)
                            }
                            Text(L10n.t(starStore.isStarring ? "点亮中…" : (starStore.isStarred ? "已 Star" : "Star")))
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                                .foregroundStyle(palette.textPrimary)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(footerNeutralButtonBackground)
                        .overlay(footerNeutralButtonBorder)
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(starStore.isStarring || starStore.isStarred)
                    .help(L10n.t(starStore.isStarred ? "已点亮 Star，感谢支持" : "为 AI NetGuard 点亮 GitHub Star"))
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .animation(.easeOut(duration: 0.2), value: starStore.isStarred)
            .animation(.easeOut(duration: 0.2), value: starStore.justStarred)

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
                showUpdateSheet = true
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
            .help("发现新版本 \(release.tagName) — 点击查看更新清单并升级")
            .contextMenu {
                Button("打开关于与更新设置") {
                    openSettingsWindow(section: .about)
                }
                Button("在 GitHub 查看") {
                    NSWorkspace.shared.open(release.htmlURL)
                }
            }

        case .downloading(let progress, _):
            Button {
                showUpdateSheet = true
            } label: {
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
            .fixedSize(horizontal: true, vertical: false)

        case .readyToInstall(let release):
            Button {
                showUpdateSheet = true
            } label: {
                HStack(spacing: 4.5) {
                    Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text("重启更新 \(release.version)")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.06, green: 0.72, blue: 0.51),
                                    Color(red: 0.02, green: 0.59, blue: 0.41)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.7)
                )
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .help("v\(release.version) 已在后台下载校验完成 — 点击查看更新清单并重启升级")
            .contextMenu {
                Button("立即重启更新至 \(release.version)") {
                    updater.installStagedAndRelaunch()
                }
                Button("打开关于与更新设置") {
                    openSettingsWindow(section: .about)
                }
            }

        case .installing:
            Button {
                showUpdateSheet = true
            } label: {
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
            .fixedSize(horizontal: true, vertical: false)

        case .checking:
            Button {
                showUpdateSheet = true
            } label: {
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
            .fixedSize(horizontal: true, vertical: false)

        case .upToDate:
            Button {
                showUpdateSheet = true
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
            .help("当前已是最新版本 v\(UpdateManager.currentVersion) — 点击查看更新日志并重新检查")

        case .error(let msg):
            Button {
                showUpdateSheet = true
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
            .help("更新失败：\(msg) — 点击查看详情并重试")

        case .idle:
            Button {
                showUpdateSheet = true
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
            .help("检查 GitHub Releases 更新与近期更新日志（当前 v\(UpdateManager.currentVersion)）")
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
            Text(L10n.t(text))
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
            Text(L10n.t(label))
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
