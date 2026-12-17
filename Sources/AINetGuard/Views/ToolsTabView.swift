import AppKit
import SwiftUI

enum ToolsSubTab: String, CaseIterable, Identifiable {
    case audit = "体检"
    case rules = "规则"
    case dryRun = "演练"

    var id: String { rawValue }
}

private struct FlowWrapLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let sz = subview.sizeThatFits(.unspecified)
            if rowWidth > 0 && rowWidth + spacing + sz.width > maxWidth + 0.5 {
                maxRowWidth = max(maxRowWidth, rowWidth)
                totalHeight += rowHeight + lineSpacing
                rowWidth = sz.width
                rowHeight = sz.height
            } else {
                rowWidth = rowWidth > 0 ? rowWidth + spacing + sz.width : sz.width
                rowHeight = max(rowHeight, sz.height)
            }
        }
        maxRowWidth = max(maxRowWidth, rowWidth)
        totalHeight += rowHeight
        return CGSize(width: proposal.width ?? maxRowWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let sz = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + spacing + sz.width > bounds.maxX + 0.5 {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            rowHeight = max(rowHeight, sz.height)
        }
    }
}

struct ToolsTabView: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.appPalette) private var palette
    let onOpenSettings: (SettingsSection?) -> Void
    let onJumpToLeakSessions: () -> Void

    @State private var subTab: ToolsSubTab = .audit
    @State private var ruleFormat: RuleClientFormat = RuleGenerator.detectedClientFormat()
    @State private var policyName: String = "PROXY"
    @State private var servicePolicies: [RuleServiceGroup: String] = [:]
    @State private var selectedServices: Set<RuleServiceGroup> = [.claude]
    @State private var customPolicyEditingApps: Set<RuleServiceGroup> = []
    @State private var proxyControllerSnapshot: ProxyControllerSnapshot? = nil
    @State private var isLoadingProxyGroups: Bool = false
    @State private var includeCustomApps: Bool = true
    @State private var ruleFeedback: String? = nil
    @State private var auditFeedback: String? = nil
    @State private var showApplyGuide: Bool = false
    @State private var lastExportedURL: URL? = nil
    @State private var showStaticIpGen: Bool = false
    @State private var showPatchNoResolve: Bool = false
    @State private var sipQuick: String = ""
    @State private var sipName: String = "静态住宅IP"
    @State private var sipProto: String = "socks5"
    @State private var sipHost: String = ""
    @State private var sipPort: String = "1080"
    @State private var sipUser: String = ""
    @State private var sipPass: String = ""
    @State private var sipDialer: String = "PROXY"
    @State private var sipUseRelay: Bool = false
    @State private var expandedGuidanceIds: Set<String> = []

    var body: some View {
        VStack(spacing: 8) {
            Picker("", selection: $subTab) {
                ForEach(ToolsSubTab.allCases) { t in
                    Text(L10n.t(t.rawValue)).tag(t)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)

            PanelDivider()

            ZStack {
                Group {
                    switch subTab {
                    case .audit:
                        auditView
                    case .rules:
                        rulesView
                    case .dryRun:
                        dryRunView
                    }
                }
                .id(subTab)
                .transition(.opacity)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .animation(AppMotion.tabFade, value: subTab)
        }
        .padding(.top, 8)
        .sheet(isPresented: $showPatchNoResolve) {
            PatchNoResolveSheet()
        }
    }

    private var auditView: some View {
        let report = engine.healthReport
        let score = report?.score ?? 0
        let coreCount = report?.items.filter { !$0.isAdvisory }.count ?? 6
        let scoreColor: Color = score >= 85 ? palette.safe : (score >= 60 ? palette.warning : palette.danger)

        return ScrollView {
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .stroke(palette.pillBg, lineWidth: 5.5)
                            .frame(width: 52, height: 52)
                        Circle()
                            .trim(from: 0, to: CGFloat(score) / 100.0)
                            .stroke(scoreColor, style: StrokeStyle(lineWidth: 5.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 52, height: 52)
                        Text("\(score)")
                            .font(.system(size: 16, weight: .bold, design: .monospaced))
                            .foregroundStyle(scoreColor)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t(score >= 85 ? "防护优秀" : (score >= 60 ? "建议加固" : "存在风险")))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                        Text(L10n.t(auditFeedback ?? "\(coreCount) 项核心体检 · 点按钮即可快速修复"))
                            .font(.system(size: 10))
                            .foregroundStyle(auditFeedback != nil ? palette.tunnel : palette.textSecondary)
                            .lineLimit(2)
                    }

                    Spacer()

                    VStack(spacing: 4) {
                        Button("重新体检") {
                            auditFeedback = nil
                            Task {
                                await engine.refreshSample()
                                await engine.runExitProbes()
                                await engine.runHealthAudit()
                            }
                        }
                        .controlSize(.small)

                        if let report, score < 100 {
                            Button {
                                let prompt = AgentPromptBuilder.auditFixPrompt(
                                    report: report,
                                    health: engine.tunnelHealth,
                                    settings: engine.settings
                                )
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(prompt, forType: .string)
                                auditFeedback = "已复制 Agent 安装与修复指令，粘贴给 Claude / Cursor 即可自动修复"
                            } label: {
                                Label("Agent 修复", systemImage: "sparkles")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.tunnel)
                            .controlSize(.mini)
                        }
                    }
                }
                .padding(10)
                .liquidGlassCard(accent: scoreColor, tint: scoreColor.opacity(0.07), cornerRadius: 11)

                if let items = report?.items {
                    ForEach(items) { item in
                        let needsAttention = item.isAdvisory ? !item.passed : (!item.passed || item.points < item.maxPoints)
                        let itemColor: Color = item.isAdvisory
                            ? (item.passed ? palette.safe : palette.warning)
                            : (!item.passed ? palette.danger : (needsAttention ? palette.warning : palette.safe))

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: item.isAdvisory
                                    ? (item.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    : (!item.passed ? "xmark.octagon.fill" : (needsAttention ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")))
                                    .font(.system(size: 13))
                                    .foregroundStyle(itemColor)
                                    .padding(.top, 1)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Text(L10n.t(item.title))
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundStyle(palette.textPrimary)
                                        Text(L10n.t(item.isAdvisory ? (item.passed ? "环境建议 · 正常" : "环境建议") : "\(item.points)/\(item.maxPoints)"))
                                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(itemColor)
                                    }
                                    Text(L10n.t(item.detail))
                                        .font(.system(size: 10))
                                        .foregroundStyle(palette.textSecondary)
                                        .lineLimit(needsAttention ? 4 : 2)
                                }

                                Spacer(minLength: 4)
                            }

                            if needsAttention {
                                if let guidance = item.guidance {
                                    let isLongGuidance = guidance.count > 44 || guidance.contains("\n")
                                    let guidanceOpen = !isLongGuidance || expandedGuidanceIds.contains(item.id)
                                    VStack(alignment: .leading, spacing: 4) {
                                        if isLongGuidance {
                                            Button {
                                                withAnimation(.easeOut(duration: 0.16)) {
                                                    if expandedGuidanceIds.contains(item.id) {
                                                        expandedGuidanceIds.remove(item.id)
                                                    } else {
                                                        expandedGuidanceIds.insert(item.id)
                                                    }
                                                }
                                            } label: {
                                                HStack(spacing: 4) {
                                                    Image(systemName: "lightbulb.fill")
                                                        .font(.system(size: 9))
                                                        .foregroundStyle(palette.warning)
                                                    Text(L10n.t(guidanceOpen ? "收起配置说明" : "查看配置说明"))
                                                        .font(.system(size: 9.5, weight: .medium))
                                                        .foregroundStyle(palette.tunnel)
                                                    Image(systemName: guidanceOpen ? "chevron.up" : "chevron.down")
                                                        .font(.system(size: 8.5, weight: .semibold))
                                                        .foregroundStyle(palette.tunnel)
                                                }
                                            }
                                            .buttonStyle(.plain)
                                        }

                                        if guidanceOpen {
                                            HStack(alignment: .top, spacing: 5) {
                                                if !isLongGuidance {
                                                    Image(systemName: "lightbulb.fill")
                                                        .font(.system(size: 9.5))
                                                        .foregroundStyle(palette.warning)
                                                        .padding(.top, 1.5)
                                                }
                                                Text(L10n.t(guidance))
                                                    .font(.system(size: 9.5))
                                                    .foregroundStyle(palette.textPrimary.opacity(0.88))
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 5)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(
                                                (palette.isDark ? Color.white : Color.black).opacity(0.05),
                                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            )
                                        }
                                    }
                                }

                                if item.fixTitle != nil || item.secondaryTitle != nil {
                                    HStack(spacing: 6) {
                                        Button {
                                            let prompt = AgentPromptBuilder.singleItemFixPrompt(
                                                item: item,
                                                health: engine.tunnelHealth
                                            )
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(prompt, forType: .string)
                                            auditFeedback = "已复制「\(item.title)」的 Agent 修复指令"
                                        } label: {
                                            Label("复制给 Agent", systemImage: "sparkles")
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)

                                        Spacer()
                                        if let secTitle = item.secondaryTitle, let secAction = item.secondaryAction {
                                            Button(L10n.t(secTitle)) {
                                                performAuditAction(secAction)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.mini)
                                        }
                                        if let fixTitle = item.fixTitle, let fixAction = item.fixAction {
                                            Button(L10n.t(fixTitle)) {
                                                performAuditAction(fixAction)
                                            }
                                            .buttonStyle(.borderedProminent)
                                            .tint(item.isAdvisory ? palette.warning : (!item.passed ? palette.danger : palette.tunnel))
                                            .controlSize(.mini)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(9)
                        .liquidGlassCard(
                            accent: needsAttention ? itemColor.opacity(0.65) : nil,
                            tint: needsAttention ? itemColor.opacity(0.05) : nil,
                            cornerRadius: 10
                        )
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
    }

    private func performAuditAction(_ action: HealthFixAction) {
        switch action {
        case .openProxySettings:
            auditFeedback = "已跳转至「设置 → 防护与出口」"
            onOpenSettings(.protectionAndProxy)
        case .openAppsSettings:
            auditFeedback = "已跳转至「设置 → 监控应用」，可点击应用地球图标调整围栏"
            onOpenSettings(.apps)
        case .openKillSwitchSettings:
            auditFeedback = "已跳转至「设置 → 防护与出口」"
            onOpenSettings(.protectionAndProxy)
        case .jumpToLeakSessions:
            onJumpToLeakSessions()
        case .jumpToRules:
            withAnimation(.easeOut(duration: 0.16)) {
                subTab = .rules
                showApplyGuide = true
            }
        case .patchNoResolve:
            auditFeedback = "已切换到「规则」：请粘贴或选择当前 .conf，为所有 IP 规则补 no-resolve"
            withAnimation(.easeOut(duration: 0.16)) { subTab = .rules }
            showPatchNoResolve = true
        case .openFirewallSettings:
            auditFeedback = "正在打开「系统设置 → 防火墙」"
            engine.applyHealthFix(action)
        case .openSystemProxySettings:
            auditFeedback = "正在打开「系统设置 → 代理」"
            engine.applyHealthFix(action)
        case .openSystemNetworkSettings:
            auditFeedback = "正在打开「系统设置 → 网络」"
            engine.applyHealthFix(action)
        case .openSystemDateTimeSettings:
            auditFeedback = "正在打开「系统设置 → 日期与时间」"
            engine.applyHealthFix(action)
        case .launchDetectedProxyApp:
            if let app = RuleGenerator.preferredProxyApp(for: engine.tunnelHealth) {
                auditFeedback = "正在打开 \(app.name)，请在客户端内开启 TUN 模式"
            }
            engine.applyHealthFix(action)
        case .bindClaudeCLI:
            auditFeedback = "已锁定 Claude CLI 代理，正在重新检测..."
            engine.applyHealthFix(action)
        case .lockExitIP:
            auditFeedback = "已将当前出口锁定为基准 IP"
            engine.applyHealthFix(action)
        case .probeExitNow:
            auditFeedback = "正在探测当前出口节点..."
            engine.applyHealthFix(action)
        case .enableKillSwitch:
            auditFeedback = "已开启断网保护（Kill Switch）"
            engine.applyHealthFix(action)
        }
    }

    private var rulesView: some View {
        let activeOverrides = servicePolicies.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let customSpecs = includeCustomApps ? RuleGenerator.customApps(from: engine.settings, fallbackPolicy: policyName) : []
        let generated = RuleGenerator.generate(
            format: ruleFormat,
            services: selectedServices,
            policyName: policyName,
            perServicePolicies: activeOverrides,
            customApps: customSpecs
        )
        let guide = RuleGenerator.guide(for: ruleFormat)
        let clientApp = RuleGenerator.detectedClientApp(for: ruleFormat)
        let selectedOrderedServices = RuleServiceGroup.allCases.filter { selectedServices.contains($0) }
        let availableToAddServices = RuleServiceGroup.allCases.filter { !selectedServices.contains($0) }
        let fallbackDefaultPolicy = policyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "PROXY"
            : policyName.trimmingCharacters(in: .whitespacesAndNewlines)

        return ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                FlowWrapLayout(spacing: 5, lineSpacing: 5) {
                    ForEach(RuleClientFormat.allCases) { fmt in
                        let active = ruleFormat == fmt
                        Button {
                            withAnimation(AppMotion.snappy) {
                                ruleFormat = fmt
                            }
                            ruleFeedback = nil
                            lastExportedURL = nil
                        } label: {
                            HStack(spacing: 4.5) {
                                ProxyClientIconView(format: fmt, size: 14)
                                Text(L10n.t(fmt.rawValue))
                                    .lineLimit(1)
                            }
                            .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(active ? palette.tunnel.opacity(0.22) : palette.pillBg)
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        active
                                            ? palette.tunnel.opacity(0.45)
                                            : (palette.isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)),
                                        lineWidth: 0.5
                                    )
                            )
                            .foregroundStyle(active ? palette.textPrimary : palette.textSecondary)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(SpringPressButtonStyle())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 8) {
                    Text("第 1 步 · 出口节点与分流应用")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)

                    HStack(spacing: 6) {
                        Text("默认出口节点")
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.textSecondary)
                            .frame(width: 72, alignment: .leading)

                        TextField("填写节点或策略组名，如 PROXY", text: $policyName)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))

                        policyMenuPicker(
                            currentTitle: "选择节点",
                            includeFollowDefault: false,
                            defaultLabel: nil,
                            onSelectPolicy: { chosen in
                                policyName = chosen
                                ruleFeedback = nil
                            }
                        )

                        Button {
                            Task { await loadProxyGroups() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(palette.textSecondary)
                                .frame(width: 22, height: 22)
                                .background(palette.pillBg, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isLoadingProxyGroups)
                        .help("从当前运行的代理客户端刷新可用策略组")
                    }

                    Divider().opacity(0.18)

                    HStack(spacing: 6) {
                        Text("需要分流的应用（\(selectedOrderedServices.count)）")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.textSecondary)
                        Spacer()

                        Menu {
                            if availableToAddServices.isEmpty {
                                Text("已添加全部内置 AI 应用")
                            } else {
                                ForEach(availableToAddServices) { svc in
                                    Button {
                                        _ = withAnimation(AppMotion.snappy) {
                                            selectedServices.insert(svc)
                                        }
                                        ruleFeedback = nil
                                    } label: {
                                        Label("添加 \(svc.rawValue)", systemImage: "plus")
                                    }
                                }
                            }
                            Divider()
                            Button {
                                onOpenSettings(.apps)
                            } label: {
                                Label("管理自定义监控应用…", systemImage: "slider.horizontal.3")
                            }
                        } label: {
                            HStack(spacing: 3.5) {
                                Image(systemName: "plus")
                                    .font(.system(size: 9.5, weight: .bold))
                                Text("添加应用")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle(palette.tunnel)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .liquidGlassPill(tint: palette.tunnel.opacity(0.14))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }

                    VStack(spacing: 6) {
                        ForEach(selectedOrderedServices) { svc in
                            let trimmedCustom = (servicePolicies[svc] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let isManualEditing = customPolicyEditingApps.contains(svc) || !trimmedCustom.isEmpty

                            HStack(spacing: 6) {
                                Text(L10n.t(svc.rawValue))
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(palette.textPrimary)
                                    .frame(width: 118, alignment: .leading)

                                policyMenuPicker(
                                    currentTitle: trimmedCustom.isEmpty
                                        ? (customPolicyEditingApps.contains(svc) ? "手动输入中" : "跟随默认 (\(fallbackDefaultPolicy))")
                                        : trimmedCustom,
                                    includeFollowDefault: true,
                                    defaultLabel: "跟随默认 (\(fallbackDefaultPolicy))",
                                    onSelectPolicy: { chosen in
                                        customPolicyEditingApps.remove(svc)
                                        servicePolicies[svc] = chosen
                                        ruleFeedback = nil
                                    },
                                    onSelectFollowDefault: {
                                        customPolicyEditingApps.remove(svc)
                                        servicePolicies.removeValue(forKey: svc)
                                        ruleFeedback = nil
                                    },
                                    onSelectManualInput: {
                                        customPolicyEditingApps.insert(svc)
                                        ruleFeedback = nil
                                    }
                                )

                                if isManualEditing {
                                    TextField("输入该应用专用节点名", text: servicePolicyBinding(for: svc))
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 10, design: .monospaced))
                                } else {
                                    Spacer(minLength: 0)
                                }

                                if selectedOrderedServices.count > 1 {
                                    Button {
                                        withAnimation(AppMotion.snappy) {
                                            selectedServices.remove(svc)
                                            customPolicyEditingApps.remove(svc)
                                            servicePolicies.removeValue(forKey: svc)
                                        }
                                        ruleFeedback = nil
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 12))
                                            .foregroundStyle(palette.textMuted)
                                    }
                                    .buttonStyle(.plain)
                                    .help("从规则中移除 \(svc.rawValue)")
                                }
                            }
                        }
                    }

                    let configuredCustomApps = RuleGenerator.customApps(from: engine.settings, fallbackPolicy: policyName)
                    if !configuredCustomApps.isEmpty {
                        HStack(spacing: 6) {
                            Toggle("含设置里的自定义应用（\(configuredCustomApps.map(\.appName).joined(separator: "、"))）", isOn: $includeCustomApps)
                                .toggleStyle(.checkbox)
                                .controlSize(.mini)
                                .font(.system(size: 10))
                                .foregroundStyle(palette.textSecondary)
                            Spacer()
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(9)
                .liquidGlassCard(cornerRadius: 10)

                ScrollView {
                    Text(L10n.t(generated))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(8)
                }
                .frame(height: (showApplyGuide || showStaticIpGen) ? 140 : 195)
                .liquidGlassCard(cornerRadius: 10)

                DisclosureGroup("已有住宅 IP？点此生成节点配置（默认直连，可选中转）", isExpanded: $showStaticIpGen) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("仅「IP 地址」和「端口」必填；若卖家提供了一整串链接，直接粘到「一键解析」会自动填好下面所有项。")
                            .font(.system(size: 9.5))
                            .foregroundStyle(palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 6) {
                            Text("一键解析")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                                .frame(width: 66, alignment: .leading)
                            TextField("支持 IP:端口:账号:密码 或 socks5://user:pass@ip:port（选填）", text: $sipQuick)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 10, design: .monospaced))
                                .onChange(of: sipQuick) { _, val in
                                    parseStaticIpQuick(val)
                                }
                        }

                        HStack(spacing: 6) {
                            Text("协议与名称")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                                .frame(width: 66, alignment: .leading)
                            Picker("", selection: $sipProto) {
                                Text("SOCKS5").tag("socks5")
                                Text("HTTP").tag("http")
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                            TextField("节点名（默认 静态住宅IP）", text: $sipName)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 10))
                        }

                        HStack(spacing: 6) {
                            HStack(spacing: 2) {
                                Text("IP 地址")
                                Text("*").foregroundStyle(palette.danger)
                            }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(palette.textSecondary)
                            .frame(width: 66, alignment: .leading)

                            TextField("例：104.249.1.2（必填）", text: $sipHost)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 10, design: .monospaced))

                            HStack(spacing: 2) {
                                Text("端口")
                                Text("*").foregroundStyle(palette.danger)
                            }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(palette.textSecondary)

                            TextField("1080", text: $sipPort)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 10, design: .monospaced))
                                .frame(width: 64)
                        }

                        HStack(spacing: 6) {
                            Text("账密(选填)")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                                .frame(width: 66, alignment: .leading)
                            TextField("用户名（卖家没给就留空）", text: $sipUser)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 10, design: .monospaced))
                            TextField("密码（卖家没给就留空）", text: $sipPass)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 10, design: .monospaced))
                        }

                        if ruleFormat == .clash || ruleFormat == .surge {
                            VStack(alignment: .leading, spacing: 5) {
                                Toggle("需要前置中转（高级，仅国内直连超时才勾）", isOn: $sipUseRelay)
                                    .toggleStyle(.checkbox)
                                    .controlSize(.mini)
                                    .font(.system(size: 10))
                                    .foregroundStyle(palette.textSecondary)

                                if sipUseRelay {
                                    HStack(spacing: 6) {
                                        Text(L10n.t(ruleFormat == .clash ? "前置策略组" : "前置节点"))
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(palette.textSecondary)
                                            .frame(width: 66, alignment: .leading)
                                        TextField(ruleFormat == .clash ? "dialer-proxy，如 PROXY" : "underlying-proxy", text: $sipDialer)
                                            .textFieldStyle(.roundedBorder)
                                            .font(.system(size: 10))
                                        policyMenuPicker(
                                            currentTitle: "选策略组",
                                            includeFollowDefault: false,
                                            defaultLabel: nil,
                                            onSelectPolicy: { chosen in
                                                sipDialer = chosen
                                            }
                                        )
                                    }
                                }
                            }
                        }

                        if sipHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("填完上方的 IP 地址和端口后即可复制使用")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(palette.warning)
                        }

                        Text(L10n.t(staticIpSnippet))
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(palette.textSecondary)
                            .textSelection(.enabled)
                            .padding(7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.pillBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                        HStack(spacing: 6) {
                            Button("复制节点配置") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(staticIpSnippet, forType: .string)
                                ruleFeedback = "已复制静态住宅 IP \(ruleFormat.rawValue) 节点配置"
                            }
                            .controlSize(.mini)

                            Button("设为上方默认出口节点") {
                                let trimmed = sipName.trimmingCharacters(in: .whitespacesAndNewlines)
                                policyName = trimmed.isEmpty ? "静态住宅IP" : trimmed
                                ruleFeedback = "已将默认出口节点同步为「\(policyName)」"
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.tunnel)
                            .controlSize(.mini)
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .padding(9)
                .liquidGlassCard(cornerRadius: 10)

                HStack(spacing: 6) {
                    Button("复制规则") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(generated, forType: .string)
                        ruleFeedback = "已复制 \(ruleFormat.rawValue) 规则"
                        withAnimation(.easeOut(duration: 0.18)) {
                            showApplyGuide = true
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.tunnel)
                    .controlSize(.small)

                    Button("导出文件") {
                        switch RuleGenerator.exportToDownloads(content: generated, format: ruleFormat) {
                        case .success(let url):
                            lastExportedURL = url
                            ruleFeedback = "已存至下载/\(url.lastPathComponent)"
                            withAnimation(.easeOut(duration: 0.18)) {
                                showApplyGuide = true
                            }
                        case .failure(let err):
                            ruleFeedback = err.localizedDescription
                        }
                    }
                    .controlSize(.small)

                    Button {
                        withAnimation(.easeOut(duration: 0.18)) {
                            showApplyGuide.toggle()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text("操作指引")
                            Image(systemName: showApplyGuide ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                    }
                    .controlSize(.small)

                    Spacer()

                    if let ruleFeedback {
                        Text(L10n.t(ruleFeedback))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(palette.safe)
                            .lineLimit(1)
                    }
                }

                if showApplyGuide {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.turn.up.right.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.tunnel)
                            Text("下一步：在 \(ruleFormat.rawValue) 中生效")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                            Spacer()
                        }

                        ForEach(Array(guide.steps.enumerated()), id: \.offset) { idx, step in
                            HStack(alignment: .top, spacing: 5) {
                                Text("\(idx + 1).")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(palette.tunnel)
                                Text(L10n.t(step))
                                    .font(.system(size: 10))
                                    .foregroundStyle(palette.textPrimary.opacity(0.92))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        Text(L10n.t(guide.tip))
                            .font(.system(size: 9.5))
                            .foregroundStyle(palette.textSecondary)

                        HStack(spacing: 6) {
                            if let clientApp {
                                Button("打开 \(clientApp.name)") {
                                    NSWorkspace.shared.openApplication(
                                        at: URL(fileURLWithPath: clientApp.path),
                                        configuration: NSWorkspace.OpenConfiguration(),
                                        completionHandler: nil
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(palette.safe)
                                .controlSize(.mini)
                            }

                            if let exported = lastExportedURL {
                                Button("在 Finder 中显示") {
                                    NSWorkspace.shared.activateFileViewerSelecting([exported])
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }

                            Button {
                                let prompt = AgentPromptBuilder.ruleApplyPrompt(
                                    format: ruleFormat,
                                    policyName: policyName,
                                    services: selectedServices,
                                    exportedPath: lastExportedURL?.path
                                )
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(prompt, forType: .string)
                                ruleFeedback = "已复制 Agent 配置规则指令"
                            } label: {
                                Label("复制给 Agent", systemImage: "sparkles")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)

                            Spacer()

                            Button("去体检验证") {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    subTab = .audit
                                }
                                Task {
                                    await engine.refreshSample()
                                    await engine.runHealthAudit()
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                    .padding(9)
                    .liquidGlassCard(accent: palette.tunnel, tint: palette.tunnel.opacity(0.06), cornerRadius: 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
        .task {
            seedServicePoliciesFromSettings()
            await loadProxyGroups()
        }
    }

    private var dryRunView: some View {
        ZStack {
            if engine.isRunningDryRun {
                VStack(spacing: 12) {
                    Spacer()
                    ProgressView()
                        .controlSize(.regular)
                    Text("正在执行安全演练…")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("使用临时空进程模拟直连拦截，对现网连接零影响")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.textSecondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 16)
                .transition(.opacity)
            } else if let report = engine.dryRunReport {
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 8) {
                            StatusBadge(
                                text: report.overallPassed ? "演练通过" : "发现异常",
                                color: report.overallPassed ? palette.safe : palette.warning,
                                filled: true
                            )
                            Text(L10n.t(engine.settings.killSwitchAction.shortLabel))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(palette.textSecondary)
                            Spacer()
                            Button("重新演练") {
                                Task { await engine.runKillSwitchDryRun() }
                            }
                            .controlSize(.mini)

                            Button("保护设置") {
                                onOpenSettings(.protectionAndProxy)
                            }
                            .controlSize(.mini)
                        }

                        ForEach(report.steps) { step in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: step.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(step.passed ? palette.safe : palette.danger)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L10n.t(step.title))
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(palette.textPrimary)
                                    Text(L10n.t(step.detail))
                                        .font(.system(size: 10))
                                        .foregroundStyle(palette.textSecondary)
                                }
                                Spacer()
                            }
                            .padding(10)
                            .liquidGlassCard(
                                accent: step.passed ? nil : palette.danger,
                                cornerRadius: 10
                            )
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
                .transition(.opacity)
            } else {
                VStack {
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 28, weight: .medium))
                            .foregroundStyle(palette.safe)

                        VStack(spacing: 4) {
                            Text("安全沙盒演练")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                            Text("使用临时空进程模拟直连泄漏与信号阻断，验证断网保护是否正常工作（零破坏）")
                                .font(.system(size: 10.5))
                                .foregroundStyle(palette.textSecondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack(spacing: 10) {
                            Button("开始演练") {
                                Task { await engine.runKillSwitchDryRun() }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.safe)
                            .controlSize(.regular)

                            Button("保护设置") {
                                onOpenSettings(.protectionAndProxy)
                            }
                            .controlSize(.regular)
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: 360)
                    .liquidGlassCard(cornerRadius: 14)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 16)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .animation(AppMotion.tabFade, value: engine.isRunningDryRun)
        .animation(AppMotion.tabFade, value: engine.dryRunReport != nil)
    }

    private func servicePolicyBinding(for service: RuleServiceGroup) -> Binding<String> {
        Binding(
            get: { servicePolicies[service] ?? "" },
            set: { val in
                servicePolicies[service] = val
                ruleFeedback = nil
            }
        )
    }

    private func seedServicePoliciesFromSettings() {
        for (target, pol) in RuleGenerator.perServicePolicies(from: engine.settings) {
            if (servicePolicies[target] ?? "").isEmpty {
                servicePolicies[target] = pol
            }
        }
    }

    private func loadProxyGroups() async {
        isLoadingProxyGroups = true
        let snap = await ProxyControllerClient.listGroups()
        proxyControllerSnapshot = snap
        isLoadingProxyGroups = false
    }

    private var selectablePolicyOptions: [(name: String, subtitle: String?)] {
        var result: [(name: String, subtitle: String?)] = []
        var seen = Set<String>()

        if let snap = proxyControllerSnapshot, snap.available {
            for g in snap.groups {
                if seen.insert(g.name).inserted {
                    result.append((g.name, g.now.isEmpty ? nil : "当前: \(g.now)"))
                }
            }
        }

        let trimmedSip = sipName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSip.isEmpty, seen.insert(trimmedSip).inserted {
            result.append((trimmedSip, "住宅 IP 节点"))
        }

        if seen.insert("PROXY").inserted {
            result.append(("PROXY", "通用默认策略"))
        }
        return result
    }

    @ViewBuilder
    private func policyMenuPicker(
        currentTitle: String,
        includeFollowDefault: Bool,
        defaultLabel: String?,
        onSelectPolicy: @escaping (String) -> Void,
        onSelectFollowDefault: (() -> Void)? = nil,
        onSelectManualInput: (() -> Void)? = nil
    ) -> some View {
        let options = selectablePolicyOptions
        let groupsAvailable = proxyControllerSnapshot?.available == true && !(proxyControllerSnapshot?.groups.isEmpty ?? true)

        Menu {
            if includeFollowDefault, let defaultLabel, let onSelectFollowDefault {
                Button(L10n.t(defaultLabel)) {
                    onSelectFollowDefault()
                }
                Divider()
            }

            if !groupsAvailable {
                Text("当前客户端未开放策略组列表，一般选 PROXY 即可")
            }

            ForEach(options, id: \.name) { opt in
                Button {
                    onSelectPolicy(opt.name)
                } label: {
                    if let sub = opt.subtitle {
                        Text("\(opt.name)  (\(sub))")
                    } else {
                        Text(L10n.t(opt.name))
                    }
                }
            }

            if let onSelectManualInput {
                Divider()
                Button("手动输入节点名…") {
                    onSelectManualInput()
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(L10n.t(currentTitle))
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
            }
            .foregroundStyle(palette.textPrimary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .liquidGlassPill()
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var staticIpSnippet: String {
        let name = sipName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "静态住宅IP" : sipName.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = sipHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "你的住宅IP" : sipHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = sipPort.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "1080" : sipPort.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = sipUser.trimmingCharacters(in: .whitespacesAndNewlines)
        let pass = sipPass.trimmingCharacters(in: .whitespacesAndNewlines)
        let dialer = sipDialer.trimmingCharacters(in: .whitespacesAndNewlines)

        switch ruleFormat {
        case .clash:
            var lines = [
                "proxies:",
                "  - name: \"\(name)\"",
                "    type: \(sipProto)",
                "    server: \(host)",
                "    port: \(port)"
            ]
            if !user.isEmpty { lines.append("    username: \"\(user)\"") }
            if !pass.isEmpty { lines.append("    password: \"\(pass)\"") }
            if sipProto == "socks5" { lines.append("    udp: true") }
            if sipUseRelay && !dialer.isEmpty { lines.append("    dialer-proxy: \"\(dialer)\"") }
            return lines.joined(separator: "\n")
        case .surge:
            var parts = [
                "\(name) = \(sipProto)",
                host,
                port
            ]
            if !user.isEmpty { parts.append("username=\(user)") }
            if !pass.isEmpty { parts.append("password=\(pass)") }
            if sipUseRelay && !dialer.isEmpty { parts.append("underlying-proxy=\(dialer)") }
            return "[Proxy]\n" + parts.joined(separator: ", ")
        default:
            let auth = (!user.isEmpty || !pass.isEmpty) ? "\(user):\(pass)@" : ""
            let remarks = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
            return "\(sipProto)://\(auth)\(host):\(port)#\(remarks)"
        }
    }

    private func parseStaticIpQuick(_ raw: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        if s.contains("://"), let url = URL(string: s), let host = url.host {
            sipProto = (url.scheme?.lowercased().hasPrefix("http") == true) ? "http" : "socks5"
            sipHost = host
            if let port = url.port { sipPort = String(port) }
            sipUser = url.user ?? ""
            sipPass = url.password ?? ""
            return
        }
        let parts = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count >= 2 {
            sipHost = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            sipPort = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if parts.count >= 3 { sipUser = parts[2].trimmingCharacters(in: .whitespacesAndNewlines) }
            if parts.count >= 4 { sipPass = parts[3...].joined(separator: ":").trimmingCharacters(in: .whitespacesAndNewlines) }
        }
    }
}


/// 「为配置补 no-resolve」：粘贴或选择当前 Shadowrocket .conf，展示补丁结果并可另存为 *.fixed.conf。
struct PatchNoResolveSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var input: String = ""
    @State private var output: String = ""
    @State private var changed: Int = 0
    @State private var sourceName: String = ""
    @State private var saveError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("为配置补 no-resolve")
                .font(.system(size: 14, weight: .semibold))
            Text("仅在 [Rule] 段为未带 no-resolve 的 IP-CIDR / IP-CIDR6 / GEOIP / IP-ASN 规则追加 no-resolve，其他内容原样保留。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button("选择 .conf 文件…") { pickFile() }
                Button("修补当前配置") { runPatch(input) }
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
                if !output.isEmpty {
                    Button("另存为 .fixed.conf") { saveAs() }
                }
            }

            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t(sourceName.isEmpty ? "当前配置（粘贴）" : sourceName)).font(.system(size: 10, weight: .semibold))
                    TextEditor(text: $input)
                        .font(.system(size: 10, design: .monospaced))
                        .frame(minWidth: 260, minHeight: 220)
                        .border(.secondary.opacity(0.3))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("修补结果").font(.system(size: 10, weight: .semibold))
                    Text(L10n.t(output.isEmpty ? "— 点击「修补当前配置」后显示 —" : output))
                        .font(.system(size: 10, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(minWidth: 260, maxWidth: .infinity, minHeight: 220, alignment: .topLeading)
                        .padding(6)
                        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
            }

            if !output.isEmpty {
                Text(L10n.t(changed == 0
                     ? "未发现需要修改的规则（已全部带 no-resolve）。"
                     : "已为 \(changed) 条规则追加 no-resolve。"))
                    .font(.system(size: 11, weight: .semibold))
            }
            if let saveError {
                Text(L10n.t(saveError)).font(.system(size: 10)).foregroundStyle(.red)
            }

            Text("注意：直接修改订阅配置会在下次订阅更新时被覆盖。请把结果另存为本地配置并切换使用，或关闭该订阅的自动更新。")
                .font(.system(size: 10))
                .foregroundStyle(.orange)

            HStack {
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 640)
    }

    private func runPatch(_ text: String) {
        let r = RuleGenerator.patchNoResolve(confText: text)
        output = r.patched
        changed = r.changedCount
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = []
        panel.allowsOtherFileTypes = true
        panel.message = "选择 Shadowrocket 导出的 .conf（不要选择 iCloud 托管的 .db）"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            input = try String(contentsOf: url, encoding: .utf8)
            sourceName = url.lastPathComponent
            runPatch(input)
        } catch {
            saveError = "读取失败：\(error.localizedDescription)"
        }
    }

    private func saveAs() {
        let panel = NSSavePanel()
        let base = sourceName.isEmpty ? "shadowrocket.conf" : sourceName
        panel.nameFieldStringValue = base.hasSuffix(".fixed.conf") ? base : base.replacingOccurrences(of: ".conf", with: "") + ".fixed.conf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try output.write(to: url, atomically: true, encoding: .utf8)
            saveError = nil
        } catch {
            saveError = "保存失败：\(error.localizedDescription)"
        }
    }
}
