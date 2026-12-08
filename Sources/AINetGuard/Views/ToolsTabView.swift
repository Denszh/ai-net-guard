import AppKit
import SwiftUI

enum ToolsSubTab: String, CaseIterable, Identifiable {
    case audit = "体检"
    case rules = "规则"
    case dryRun = "演练"

    var id: String { rawValue }
}

struct ToolsTabView: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.appPalette) private var palette
    let onOpenSettings: (SettingsSection?) -> Void
    let onJumpToLeakSessions: () -> Void

    @State private var subTab: ToolsSubTab = .audit
    @State private var ruleFormat: RuleClientFormat = RuleGenerator.detectedClientFormat()
    @State private var policyName: String = "PROXY"
    @State private var splitPoliciesByService: Bool = false
    @State private var servicePolicies: [RuleServiceGroup: String] = [:]
    @State private var selectedServices: Set<RuleServiceGroup> = [.claude, .openai, .cursor]
    @State private var includeCustomApps: Bool = true
    @State private var ruleFeedback: String? = nil
    @State private var auditFeedback: String? = nil
    @State private var showApplyGuide: Bool = false
    @State private var lastExportedURL: URL? = nil
    @State private var showStaticIpGen: Bool = false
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
                    Text(t.rawValue).tag(t)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)

            PanelDivider()

            switch subTab {
            case .audit:
                auditView
            case .rules:
                rulesView
            case .dryRun:
                dryRunView
            }
        }
        .padding(.top, 8)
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
                        Text(score >= 85 ? "防护优秀" : (score >= 60 ? "建议加固" : "存在风险"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                        Text(auditFeedback ?? "\(coreCount) 项核心体检 · 点按钮即可快速修复")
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
                                        Text(item.title)
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundStyle(palette.textPrimary)
                                        Text(item.isAdvisory ? (item.passed ? "环境建议 · 正常" : "环境建议") : "\(item.points)/\(item.maxPoints)")
                                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(itemColor)
                                    }
                                    Text(item.detail)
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
                                                    Text(guidanceOpen ? "收起配置说明" : "查看配置说明")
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
                                                Text(guidance)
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
                                            Button(secTitle) {
                                                performAuditAction(secAction)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.mini)
                                        }
                                        if let fixTitle = item.fixTitle, let fixAction = item.fixAction {
                                            Button(fixTitle) {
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
        let activeOverrides = splitPoliciesByService ? servicePolicies : [:]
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

        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(RuleClientFormat.allCases) { fmt in
                            let active = ruleFormat == fmt
                            Button {
                                ruleFormat = fmt
                                ruleFeedback = nil
                                lastExportedURL = nil
                            } label: {
                                HStack(spacing: 4.5) {
                                    ProxyClientIconView(format: fmt, size: 14)
                                    Text(fmt.rawValue)
                                }
                            }
                            .buttonStyle(.plain)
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
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("默认节点名")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textSecondary)
                        TextField("PROXY（填客户端节点或策略组名）", text: $policyName)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))
                        Button {
                            withAnimation(.easeOut(duration: 0.16)) {
                                splitPoliciesByService.toggle()
                                if splitPoliciesByService {
                                    seedServicePoliciesFromSettings()
                                }
                            }
                        } label: {
                            Text(splitPoliciesByService ? "已按应用分流" : "分应用节点")
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3.5)
                                .background(splitPoliciesByService ? palette.tunnel.opacity(0.22) : palette.pillBg)
                                .foregroundStyle(splitPoliciesByService ? palette.tunnel : palette.textSecondary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    if splitPoliciesByService {
                        VStack(spacing: 4) {
                            ForEach(RuleServiceGroup.allCases.filter { selectedServices.contains($0) }) { svc in
                                HStack(spacing: 6) {
                                    Text(svc.rawValue)
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(palette.textSecondary)
                                        .frame(width: 118, alignment: .leading)
                                    TextField("留空用 \(policyName)", text: servicePolicyBinding(for: svc))
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 10, design: .monospaced))
                                }
                            }
                        }
                        .padding(7)
                        .background(
                            (palette.isDark ? Color.white : Color.black).opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(RuleServiceGroup.allCases) { svc in
                            let on = selectedServices.contains(svc)
                            Button {
                                if on && selectedServices.count > 1 {
                                    selectedServices.remove(svc)
                                } else {
                                    selectedServices.insert(svc)
                                }
                                ruleFeedback = nil
                            } label: {
                                Text(svc.rawValue)
                                    .font(.system(size: 10, weight: .medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(on ? palette.safe.opacity(0.20) : palette.pillBg)
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(
                                                on
                                                    ? palette.safe.opacity(0.45)
                                                    : (palette.isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)),
                                                lineWidth: 0.5
                                            )
                                    )
                                    .foregroundStyle(on ? palette.safe : palette.textSecondary)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                let configuredCustomApps = RuleGenerator.customApps(from: engine.settings, fallbackPolicy: policyName)
                if !configuredCustomApps.isEmpty {
                    HStack(spacing: 5) {
                        Button {
                            includeCustomApps.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: includeCustomApps ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 10))
                                Text("含自定义应用 (\(configuredCustomApps.count))")
                                    .font(.system(size: 9.5, weight: .medium))
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(includeCustomApps ? palette.tunnel.opacity(0.18) : palette.pillBg)
                            .foregroundStyle(includeCustomApps ? palette.tunnel : palette.textSecondary)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                ForEach(configuredCustomApps, id: \.appName) { item in
                                    Text("\(item.appName) → \(item.policy)")
                                        .font(.system(size: 9, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2.5)
                                        .background(palette.pillBg)
                                        .foregroundStyle(palette.textSecondary)
                                        .clipShape(Capsule())
                                }
                            }
                        }
                    }
                }

                ScrollView {
                    Text(generated)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(8)
                }
                .frame(height: (showApplyGuide || splitPoliciesByService || showStaticIpGen) ? 140 : 210)
                .liquidGlassCard(cornerRadius: 10)

                DisclosureGroup("已有住宅 IP 生成节点配置（默认直连，可选中转）", isExpanded: $showStaticIpGen) {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("快捷粘贴 IP:端口:账号:密码 或 socks5://user:pass@ip:port", text: $sipQuick)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 10, design: .monospaced))
                            .onChange(of: sipQuick) { _, val in
                                parseStaticIpQuick(val)
                            }

                        HStack(spacing: 5) {
                            TextField("节点名", text: $sipName)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 10))
                            Picker("", selection: $sipProto) {
                                Text("SOCKS5").tag("socks5")
                                Text("HTTP").tag("http")
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                        }

                        HStack(spacing: 5) {
                            TextField("住宅 IP", text: $sipHost)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 10, design: .monospaced))
                            TextField("端口", text: $sipPort)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 10, design: .monospaced))
                                .frame(width: 68)
                        }

                        HStack(spacing: 5) {
                            TextField("账号 (可空)", text: $sipUser)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 10, design: .monospaced))
                            TextField("密码 (可空)", text: $sipPass)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 10, design: .monospaced))
                        }

                        if ruleFormat == .clash || ruleFormat == .surge {
                            HStack(spacing: 6) {
                                Toggle("需要前置中转（链式代理）", isOn: $sipUseRelay)
                                    .toggleStyle(.checkbox)
                                    .controlSize(.mini)
                                    .font(.system(size: 10))
                                    .foregroundStyle(palette.textSecondary)
                                if sipUseRelay {
                                    TextField(ruleFormat == .clash ? "中转策略组 (dialer-proxy)" : "前置节点 (underlying-proxy)", text: $sipDialer)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 10))
                                }
                            }
                        }

                        Text(staticIpSnippet)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(palette.textSecondary)
                            .textSelection(.enabled)
                            .padding(7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.pillBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                        HStack(spacing: 6) {
                            Button(ruleFormat == .clash ? "复制节点 YAML" : (ruleFormat == .surge ? "复制节点配置" : "复制节点链接")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(staticIpSnippet, forType: .string)
                                ruleFeedback = "已复制静态住宅 IP \(ruleFormat.rawValue) 节点配置"
                            }
                            .controlSize(.mini)

                            Button("同步到默认节点名") {
                                let trimmed = sipName.trimmingCharacters(in: .whitespacesAndNewlines)
                                policyName = trimmed.isEmpty ? "静态住宅IP" : trimmed
                                ruleFeedback = "已将默认节点名同步为「\(policyName)」"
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
                .padding(8)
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
                        Text(ruleFeedback)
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
                                Text(step)
                                    .font(.system(size: 10))
                                    .foregroundStyle(palette.textPrimary.opacity(0.92))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        Text(guide.tip)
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
    }

    private var dryRunView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("安全沙盒演练：使用临时空进程模拟直连泄漏与信号阻断，零破坏。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.textSecondary)

                    HStack(spacing: 8) {
                        Button(engine.isRunningDryRun ? "演练中..." : "开始演练") {
                            Task { await engine.runKillSwitchDryRun() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.safe)
                        .controlSize(.small)
                        .disabled(engine.isRunningDryRun)

                        Button("保护设置") {
                            onOpenSettings(.protectionAndProxy)
                        }
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .liquidGlassCard(cornerRadius: 11)

                if let report = engine.dryRunReport {
                    HStack {
                        StatusBadge(
                            text: report.overallPassed ? "演练通过" : "发现异常",
                            color: report.overallPassed ? palette.safe : palette.warning,
                            filled: true
                        )
                        Spacer()
                        Text(engine.settings.killSwitchAction.shortLabel)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(palette.textSecondary)
                    }

                    ForEach(report.steps) { step in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: step.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(step.passed ? palette.safe : palette.danger)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(step.title)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(palette.textPrimary)
                                Text(step.detail)
                                    .font(.system(size: 10))
                                    .foregroundStyle(palette.textSecondary)
                            }
                            Spacer()
                        }
                        .padding(9)
                        .liquidGlassCard(
                            accent: step.passed ? nil : palette.danger,
                            cornerRadius: 10
                        )
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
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
