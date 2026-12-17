import AppKit
import SwiftUI

struct QuickRouteTarget: Identifiable, Equatable {
    let id: String
}

struct AppRouteQuickSheet: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemColorScheme

    let appId: String

    @State private var controllerSnap: ProxyControllerSnapshot? = nil
    @State private var isLoadingController: Bool = true
    @State private var selectedGroupName: String = ""
    @State private var autoRelaxOnSwitch: Bool = true
    @State private var editPolicyName: String = ""
    @State private var editCountries: String = ""
    @State private var feedbackMessage: String? = nil
    @State private var feedbackIsError: Bool = false
    @State private var generatedRulesPreview: String? = nil

    private var palette: AppPalette {
        AppPalette.resolve(mode: engine.settings.themeMode, systemScheme: systemColorScheme)
    }

    private var appConfig: MonitoredAppConfig? {
        engine.settings.monitoredApps.first(where: { $0.id == appId })
    }

    private var selectedGroup: ProxyGroupInfo? {
        controllerSnap?.groups.first(where: { $0.name == selectedGroupName })
            ?? controllerSnap?.groups.first
    }

    private var detectedClientFormat: RuleClientFormat {
        RuleGenerator.detectedClientFormat(proxySource: engine.tunnelHealth.detectedProxySource)
    }

    private var detectedClientApp: (name: String, path: String)? {
        RuleGenerator.detectedClientApp(for: detectedClientFormat) ?? RuleGenerator.detectedAnyProxyApp()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                if let app = appConfig {
                    AppIconView(bundlePath: app.bundlePath, fallbackSymbol: app.iconSymbol, size: 24, appNameHint: app.name)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("快捷换节点 / 改道 · \(app.name)")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                        Text("策略: \(app.customPolicyName.isEmpty ? "跟随默认 (PROXY)" : app.customPolicyName) · 地区: \(app.expectedCountries.isEmpty ? "不限" : app.expectedCountries) · 锁IP: \(app.freezeOnExitIPChange ? "开" : "关")")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(palette.textSecondary)
                    }
                } else {
                    Text("快捷换节点 / 改道")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    hotSwitchCard
                    universalActionsCard

                    if let feedbackMessage {
                        Text(L10n.t(feedbackMessage))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(feedbackIsError ? palette.danger : palette.safe)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassCard(
                                accent: feedbackIsError ? palette.danger : palette.safe,
                                tint: (feedbackIsError ? palette.danger : palette.safe).opacity(0.10),
                                cornerRadius: 9
                            )
                    }

                    if let generatedRulesPreview {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.t(detectedClientFormat == .shadowrocket
                                 ? "已复制单应用独立模块（粘贴到 Shadowrocket「配置 → 模块」，切勿覆盖当前主 .conf）："
                                 : "已复制替换规则（可直接粘贴覆盖代理客户端旧规则）："))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(palette.textSecondary)
                            ScrollView {
                                Text(L10n.t(generatedRulesPreview))
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(palette.textPrimary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(maxHeight: 110)
                            .padding(8)
                            .background(Color.black.opacity(palette.isDark ? 0.35 : 0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .padding(10)
                        .liquidGlassCard(cornerRadius: 10)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 520, height: 495)
        .background(palette.isDark ? Color(red: 0.07, green: 0.11, blue: 0.18) : Color(NSColor.windowBackgroundColor))
        .onAppear {
            if let app = appConfig {
                editPolicyName = app.customPolicyName
                editCountries = app.expectedCountries
                autoRelaxOnSwitch = (app.id != "claude")
            }
            Task { await reloadController() }
        }
    }

    private var hotSwitchCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if isLoadingController {
                    ProgressView().controlSize(.mini)
                    Text("正在探测 Clash / Mihomo 本地热切通道…")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                } else if let snap = controllerSnap, snap.available {
                    Image(systemName: "bolt.circle.fill")
                        .foregroundStyle(palette.safe)
                    Text("已直连 \(snap.source)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                } else {
                    Image(systemName: "arrow.triangle.branch")
                        .foregroundStyle(palette.tunnel)
                    Text("当前客户端未开启热切控制通道（使用下方通用改道）")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                }
                Spacer()
                Button("刷新") {
                    Task { await reloadController() }
                }
                .controlSize(.mini)
            }

            if let snap = controllerSnap, snap.available, !snap.groups.isEmpty {
                HStack(spacing: 8) {
                    Text("策略组")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.textSecondary)
                    Picker("", selection: $selectedGroupName) {
                        ForEach(snap.groups) { g in
                            Text("\(g.name) (\(g.type) · \(g.now))").tag(g.name)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }

                if let g = selectedGroup {
                    if !g.canSwitch {
                        Text("策略组「\(g.name)」为 \(g.type) 自动测速/故障转移组（当前：\(g.now)），如需手动切请选 Selector 组。")
                            .font(.system(size: 10))
                            .foregroundStyle(palette.textSecondary)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 6)], spacing: 6) {
                            ForEach(g.all, id: \.self) { node in
                                let isActive = (node == g.now)
                                let delay = g.nodeDelays[node]
                                Button {
                                    Task { await performHotSwitch(group: g.name, node: node) }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(L10n.t(isActive ? "✓ \(node)" : node))
                                            .lineLimit(1)
                                        Spacer(minLength: 2)
                                        if let delay {
                                            Text("\(delay)ms")
                                                .font(.system(size: 9, design: .monospaced))
                                                .opacity(0.75)
                                        }
                                    }
                                    .font(.system(size: 10.5, weight: isActive ? .semibold : .regular))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(isActive ? palette.safe.opacity(0.20) : palette.pillBg)
                                    .foregroundStyle(isActive ? palette.safe : palette.textPrimary)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7)
                                            .stroke(isActive ? palette.safe.opacity(0.65) : palette.cardStrokeTop, lineWidth: 1)
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: 7))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                Toggle("切换节点时自动放开该应用旧地区限制与 IP 锁，避免误冻结", isOn: $autoRelaxOnSwitch)
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary)
            } else if !isLoadingController {
                Text("如果你当前使用的是 Shadowrocket 或未开启 Mihomo Socket/Controller 的客户端，直接点下方按钮即可「保留监控放开地区锁」或「一键改回默认代理并替换规则」。")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(11)
        .liquidGlassCard(cornerRadius: 11)
    }

    private var universalActionsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("通用分流与一键改走其他节点")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.textPrimary)

            Text("💡 关闭应用监控不会撤回已写入代理软件的分流规则。建议填「策略组名」（如 Google、PROXY），不要写死单个节点名；节点挂了点下方「一键改走默认代理」。")
                .font(.system(size: 9.5))
                .foregroundStyle(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                TextField("分流策略组名 (如 Google / PROXY)", text: $editPolicyName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 10.5, design: .monospaced))
                TextField("允许国家 (如 US / 留空)", text: $editCountries)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 10.5, design: .monospaced))
                    .frame(width: 152)
                Button("保存分流") {
                    engine.updateAppRoutePolicy(
                        appId: appId,
                        policyName: editPolicyName,
                        countries: editCountries,
                        unlockIP: false
                    )
                    feedbackIsError = false
                    if detectedClientFormat == .shadowrocket {
                        let name = appConfig?.name ?? appId
                        feedbackMessage = "① AI NetGuard 已保存分流配置 ✅\n② 请点下方「复制单应用独立模块」并粘贴到 Shadowrocket「配置 → 模块」覆盖「AI NetGuard · \(name)」（切勿改主 .conf）⏳"
                    } else {
                        feedbackMessage = "已更新分流配置（如修改了策略名，请在工具页同步更新客户端规则）"
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.tunnel)
                .controlSize(.small)
            }

            HStack(spacing: 7) {
                Button("放开地区/IP锁 (保留监控)") {
                    engine.relaxAppRouteGuard(appId: appId)
                    editCountries = ""
                    feedbackIsError = false
                    if detectedClientFormat == .shadowrocket {
                        let name = appConfig?.name ?? appId
                        feedbackMessage = "① AI NetGuard 已放开该应用地区限制与锁 IP ✅\n② 如代理软件仍强制分流，请到 Shadowrocket「配置 → 模块」取消勾选「AI NetGuard · \(name)」⏳"
                    } else {
                        feedbackMessage = "已清除该应用地区限制与锁IP，可直接在代理软件切其他节点，不会误冻结"
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("复制单应用独立模块") {
                    if let app = appConfig {
                        var draft = app
                        let trimmedPol = editPolicyName.trimmingCharacters(in: .whitespacesAndNewlines)
                        draft.customPolicyName = trimmedPol.isEmpty ? "PROXY" : trimmedPol
                        let res = RuleGenerator.generateSingleApp(
                            format: detectedClientFormat,
                            app: draft,
                            defaultPolicy: "PROXY"
                        )
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(res.rules, forType: .string)
                        generatedRulesPreview = res.rules
                        feedbackIsError = false
                        if detectedClientFormat == .shadowrocket {
                            feedbackMessage = "① 已复制「\(res.moduleName)」独立模块到剪贴板 ✅\n② 打开 Shadowrocket「配置 → 模块」新增或覆盖同名模块（切勿覆盖当前主 .conf）⏳"
                        } else {
                            feedbackMessage = "已复制 \(app.name) 的 \(detectedClientFormat.rawValue) 单应用规则"
                        }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack(spacing: 7) {
                Button("一键改走默认代理并更新规则") {
                    let result = engine.resetAppRouteToDefault(appId: appId)
                    editPolicyName = ""
                    editCountries = ""
                    feedbackIsError = false
                    if result.format == .shadowrocket, let app = appConfig {
                        var resetApp = app
                        resetApp.customPolicyName = "PROXY"
                        let single = RuleGenerator.generateSingleApp(
                            format: .shadowrocket,
                            app: resetApp,
                            defaultPolicy: "PROXY"
                        )
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(single.rules, forType: .string)
                        generatedRulesPreview = single.rules
                        feedbackMessage = "① AI NetGuard 已重置为默认代理并放开锁 IP ✅\n② Shadowrocket 还需一步：打开「配置 → 模块」取消勾选「\(single.moduleName)」（或粘贴剪贴板模块覆盖同名模块）；切勿覆盖当前主 .conf，若仍走旧节点请检查当前主 .conf 或重复模块中是否残留旧规则 ⏳"
                    } else {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(result.rules, forType: .string)
                        generatedRulesPreview = result.rules
                        feedbackMessage = "已重置为默认代理并复制新版 \(result.format.rawValue) 规则，粘贴覆盖代理客户端旧规则即可"
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.safe)
                .controlSize(.small)

                if let clientApp = detectedClientApp {
                    Button("打开 \(clientApp.name)") {
                        NSWorkspace.shared.openApplication(
                            at: URL(fileURLWithPath: clientApp.path),
                            configuration: NSWorkspace.OpenConfiguration(),
                            completionHandler: nil
                        )
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(11)
        .liquidGlassCard(cornerRadius: 11)
    }

    private func reloadController() async {
        isLoadingController = true
        let snap = await ProxyControllerClient.listGroups()
        controllerSnap = snap
        if snap.available, !snap.groups.isEmpty {
            let best = ProxyControllerClient.inferBestGroup(
                appName: appConfig?.name ?? "",
                customPolicyName: appConfig?.customPolicyName ?? "",
                groups: snap.groups
            )
            if let best {
                selectedGroupName = best
            } else if selectedGroupName.isEmpty || !snap.groups.contains(where: { $0.name == selectedGroupName }) {
                selectedGroupName = snap.groups[0].name
            }
        }
        isLoadingController = false
    }

    private func performHotSwitch(group: String, node: String) async {
        let res = await ProxyControllerClient.switchNode(group: group, node: node)
        if res.ok {
            if autoRelaxOnSwitch {
                engine.relaxAppRouteGuard(appId: appId)
                editCountries = ""
            } else {
                Task { await engine.runExitProbes() }
            }
            feedbackIsError = false
            feedbackMessage = "已将「\(group)」热切到「\(node)」\(autoRelaxOnSwitch ? "并放开旧地区/IP锁" : "")"
            await reloadController()
        } else {
            feedbackIsError = true
            feedbackMessage = "热切失败: \(res.error ?? "未知错误")"
        }
    }
}
