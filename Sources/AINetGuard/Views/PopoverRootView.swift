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
    @Namespace private var tabThumbNamespace
    @State private var selectedTab: PopoverTab = .overview
    @State private var filterAppId: String? = nil
    @State private var filterOnlyAnomalies: Bool = false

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
            HStack(spacing: 7) {
                Image(nsImage: MenuBarIconRenderer.image(
                    frameIndex: 2,
                    isAlert: engine.overallStatus == .leak || !engine.frozenApps.isEmpty
                ))
                .renderingMode(.template)
                .foregroundStyle(palette.textPrimary)

                VStack(alignment: .leading, spacing: 1) {
                    Text("AI NetGuard")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text(engine.tunnelHealth.detectedProxySource)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.textSecondary)
                }
            }

            Spacer()

            StatusBadge(
                text: engine.overallStatus.title,
                color: palette.color(for: engine.overallStatus),
                filled: true
            )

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
            .help("刷新状态与出口")

            Button {
                openSettingsWindow()
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
            }
            .buttonStyle(.borderless)
            .help("打开设置")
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

    private var footerBar: some View {
        HStack(spacing: 5) {
            TunnelPill(
                label: "代理:\(engine.tunnelHealth.detectedProxyPort)",
                active: engine.tunnelHealth.proxyPortOpen
            )
            ForEach(engine.tunnelHealth.activeTunnels.prefix(2)) { tunnel in
                TunnelPill(label: "\(tunnel.label):\(tunnel.interface)", active: true)
            }

            Spacer()

            Text(Self.timeFormatter.string(from: engine.lastUpdated))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(palette.textSecondary)

            Button("退出") {
                engine.resumeAllFrozenApps()
                engine.flushStats()
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(palette.textSecondary)
            .padding(.leading, 6)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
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

    var body: some View {
        HStack(spacing: 3.5) {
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
