import AppKit
import Combine
import Network
import SwiftUI

enum OnboardingStep: Int, CaseIterable {
    case scan = 0
    case exitIP = 1
    case checklist = 2
    case rules = 3
    case verify = 4

    var shortTitle: String {
        switch self {
        case .scan: return "环境检测"
        case .exitIP: return "稳定出口"
        case .checklist: return "补齐防护"
        case .rules: return "分流规则"
        case .verify: return "验证完成"
        }
    }
}

private enum ExitIPCardMode: String {
    case manualISP
    case lockCurrent
    case skip
}

private struct ScaleTapButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.75), value: configuration.isPressed)
    }
}

struct OnboardingWizardView: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.colorScheme) private var systemColorScheme
    @ObservedObject private var router = OnboardingRouter.shared

    let onClose: () -> Void

    @State private var step: OnboardingStep = .scan
    @State private var movingForward: Bool = true
    @State private var isScanning: Bool = true
    @State private var didBootstrapApps: Bool = false

    // Step 1: Exit IP state
    @State private var exitMode: ExitIPCardMode = .lockCurrent
    @State private var skipReason: OnboardingExitIPChoice = .skippedClaudeNotRegistered
    @State private var ispQuickPaste: String = ""
    @State private var ispNodeName: String = "住宅出口"
    @State private var ispProto: String = "socks5"
    @State private var ispHost: String = ""
    @State private var ispPort: String = "1080"
    @State private var ispUser: String = ""
    @State private var ispPass: String = ""
    @State private var ispDialer: String = "PROXY"
    @State private var ispUseRelay: Bool = false
    @State private var exitFeedback: String? = nil

    // Step 2: Checklist state
    @State private var showPassedItems: Bool = false

    // Step 3: Rules state
    @State private var ruleFormat: RuleClientFormat = .shadowrocket
    @State private var showRuleSource: Bool = false
    @State private var exportedRuleURL: URL? = nil
    @State private var ruleFeedback: String? = nil
    @State private var copiedAgentPrompt: Bool = false

    // Step 4: Verify state
    @State private var isVerifying: Bool = false
    @State private var verifySpinAngle: Double = 0
    @State private var verifyPulsePhase: Bool = false

    private let pollTimer = Timer.publish(every: 2.5, on: .main, in: .common).autoconnect()

    private var palette: AppPalette {
        AppPalette.resolve(mode: engine.settings.themeMode, systemScheme: systemColorScheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            topProgressBar
            PanelDivider()

            ZStack {
                stepBody
                    .id(step)
                    .transition(.asymmetric(
                        insertion: .move(edge: movingForward ? .trailing : .leading).combined(with: .opacity),
                        removal: .move(edge: movingForward ? .leading : .trailing).combined(with: .opacity)
                    ))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .animation(.spring(response: 0.36, dampingFraction: 0.86), value: step)

            PanelDivider()
            bottomActionBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PopoverBackdrop().ignoresSafeArea())
        .environment(\.appPalette, palette)
        .environment(\.glassTint, engine.settings.glassTint)
        .preferredColorScheme(engine.settings.themeMode.preferredScheme)
        .onAppear {
            syncInitialState()
        }
        .onChange(of: router.requestRevision) { _, _ in
            syncInitialState()
        }
        .onReceive(pollTimer) { _ in
            guard step == .checklist else { return }
            Task {
                await engine.refreshSample()
                await engine.runHealthAudit()
            }
        }
    }

    // MARK: - Top Progress & Dismissal

    private var topProgressBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                SelfAppIconView(size: 26, isAlert: false)

                VStack(alignment: .leading, spacing: 1) {
                    Text("AI NetGuard 向导")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("第 \(step.rawValue + 1) 步 · \(step.shortTitle)")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textSecondary)
                }

                Spacer()

                Button("稍后再说") {
                    markCompletedAndClose(openDashboard: false)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(palette.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .liquidGlassPill()
            }

            HStack(spacing: 6) {
                ForEach(OnboardingStep.allCases, id: \.rawValue) { item in
                    let isDone = item.rawValue < step.rawValue
                    let isActive = item == step
                    Capsule()
                        .fill(
                            isDone
                                ? palette.safe
                                : (isActive ? palette.tunnel : (palette.isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.10)))
                        )
                        .frame(height: 4.5)
                        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: step)
                        .onTapGesture {
                            if item.rawValue < step.rawValue {
                                navigate(to: item)
                            }
                        }
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 26)
        .padding(.bottom, 12)
    }

    // MARK: - Step Dispatcher

    @ViewBuilder
    private var stepBody: some View {
        switch step {
        case .scan:
            scanStepView
        case .exitIP:
            exitIPStepView
        case .checklist:
            checklistStepView
        case .rules:
            rulesStepView
        case .verify:
            verifyStepView
        }
    }

    // MARK: - Step 0: Scan & Choose AI Apps

    private var scanStepView: some View {
        let h = engine.tunnelHealth
        let isPureTun = !h.proxyPortOpen && h.shadowrocketTunnelUp
        let proxyOnline = h.proxyPortOpen || isPureTun
        let probe = engine.claudeProbe ?? engine.generalProbe
        let quality = engine.exitIPQuality
        let detectedApp = RuleGenerator.preferredProxyApp(for: h)

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(palette.tunnel.opacity(0.16))
                            .frame(width: 44, height: 44)
                        Image(systemName: isScanning ? "dot.radiowaves.left.and.right" : "checkmark.shield.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(proxyOnline ? palette.tunnel : palette.warning)
                            .symbolEffect(.pulse, isActive: isScanning)
                            .contentTransition(.symbolEffect(.replace))
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(isScanning ? "正在扫描你的代理与网络…" : "已识别本机网络环境")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                        Text("先确认代理客户端，再勾选你需要保护的 AI 工具。")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                }

                // Detected Proxy + Exit Cards
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 7) {
                            if let appPath = h.detectedProxyAppPath ?? detectedApp?.path {
                                AppIconView(bundlePath: appPath, fallbackSymbol: "network", size: 22, appNameHint: h.detectedProxyAppName ?? detectedApp?.name)
                            } else {
                                Image(systemName: "network")
                                    .font(.system(size: 16))
                                    .foregroundStyle(palette.tunnel)
                            }
                            Text("代理客户端")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(palette.textSecondary)
                            Spacer()
                            StatusBadge(
                                text: proxyOnline ? "已在线" : "未运行",
                                color: proxyOnline ? palette.safe : palette.warning,
                                filled: true
                            )
                        }

                        Text(proxyOnline ? (h.detectedProxyAppName ?? h.detectedProxySource) : (detectedApp?.name ?? "未检测到代理"))
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            Text(proxyOnline ? (isPureTun ? "虚拟网卡已接管" : "端口 \(h.detectedProxyPort) · \(h.shadowrocketTunnelUp ? "TUN 已开" : "未开 TUN")") : "请先启动代理客户端")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.textSecondary)
                            Spacer()
                            if !proxyOnline, let app = detectedApp {
                                Button("打开") {
                                    openApp(at: app.path)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(palette.tunnel)
                                .controlSize(.mini)
                            }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .liquidGlassCard(accent: proxyOnline ? palette.safe : palette.warning, tint: (proxyOnline ? palette.safe : palette.warning).opacity(0.05), cornerRadius: 12)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Text(CountryFlag.emoji(for: probe?.country ?? quality?.country))
                                .font(.system(size: 16))
                            Text("当前出口 IP")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(palette.textSecondary)
                            Spacer()
                            if let q = quality {
                                StatusBadge(
                                    text: q.isUnsupportedForClaude ? "地区受限" : (q.isHostingDatacenter ? "机房 IP" : "住宅 ISP"),
                                    color: q.isUnsupportedForClaude ? palette.danger : (q.isHostingDatacenter ? palette.warning : palette.safe),
                                    filled: true
                                )
                            }
                        }

                        Text(probe?.ip ?? quality?.ip ?? (proxyOnline ? "探测中…" : "等待代理"))
                            .font(.system(size: 15, weight: .bold, design: .monospaced))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)

                        HStack {
                            Text(quality.map { "\($0.country) · \($0.isp)" } ?? (probe?.country.map { "地区 \($0)" } ?? "点击刷新检测当前出口"))
                                .font(.system(size: 11))
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                            Spacer()
                            Button {
                                Task { await rescanEnvironment() }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(palette.tunnel)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .liquidGlassCard(cornerRadius: 12)
                }

                // Select AI Apps
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("你要保护哪些 AI 工具？")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        Text("按实际勾选计分，未选 Claude 不考核相关项")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textMuted)
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 136), spacing: 8)], spacing: 8) {
                        ForEach(engine.settings.monitoredApps) { app in
                            aiAppSelectionCard(app)
                        }
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
        }
    }

    private func aiAppSelectionCard(_ app: MonitoredAppConfig) -> some View {
        let selected = app.enabled
        return Button {
            toggleAppEnabled(app.id)
        } label: {
            HStack(spacing: 8) {
                AppIconView(bundlePath: app.bundlePath, fallbackSymbol: app.iconSymbol, size: 20, appNameHint: app.name)
                Text(app.name)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13.5))
                    .foregroundStyle(selected ? palette.safe : palette.textMuted)
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? palette.safe.opacity(0.14) : (palette.isDark ? Color.white.opacity(0.06) : Color.white.opacity(0.50)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? palette.safe.opacity(0.55) : (palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)), lineWidth: 0.8)
            )
        }
        .buttonStyle(ScaleTapButtonStyle())
    }

    // MARK: - Step 1: Stable Exit IP

    private var exitIPStepView: some View {
        let probe = engine.claudeProbe ?? engine.generalProbe
        let quality = engine.exitIPQuality
        let usesClaude = engine.settings.hasClaudeEnabled

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("配置稳定的出口 IP")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(palette.textPrimary)
                    Text(usesClaude ? "Claude 建议固定住宅 / ISP 出口；其他应用可按需跳过。" : "已选工具不强制独立家宽，可锁定当前节点或直接跳过。")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                }

                // Card 1: Fill Residential / ISP IP
                selectableOptionCard(
                    active: exitMode == .manualISP,
                    icon: "house.and.flag.fill",
                    iconColor: palette.tunnel,
                    title: "我有家宽 / ISP 出口 IP，现在填入",
                    subtitle: "填写后自动生成节点配置，并将该 IP 设为出口基准"
                ) {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        exitMode = .manualISP
                    }
                } expandedContent: {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("快捷粘贴 IP:端口:账号:密码 或 socks5://user:pass@ip:port", text: $ispQuickPaste)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))
                            .onChange(of: ispQuickPaste) { _, val in
                                parseStaticIPQuick(val)
                            }

                        HStack(spacing: 8) {
                            TextField("节点名（如 住宅出口）", text: $ispNodeName)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11))
                            Picker("", selection: $ispProto) {
                                Text("SOCKS5").tag("socks5")
                                Text("HTTP").tag("http")
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                        }

                        HStack(spacing: 8) {
                            TextField("住宅 IP / 域名", text: $ispHost)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11, design: .monospaced))
                            TextField("端口", text: $ispPort)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(width: 68)
                        }

                        HStack(spacing: 8) {
                            TextField("账号 (可选)", text: $ispUser)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11, design: .monospaced))
                            TextField("密码 (可选)", text: $ispPass)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11, design: .monospaced))
                        }

                        if ruleFormat == .clash || ruleFormat == .surge {
                            HStack(spacing: 8) {
                                Toggle("需要前置中转（链式代理）", isOn: $ispUseRelay)
                                    .toggleStyle(.checkbox)
                                    .controlSize(.mini)
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.textSecondary)
                                if ispUseRelay {
                                    TextField(ruleFormat == .clash ? "中转策略组 (dialer-proxy)" : "前置节点 (underlying-proxy)", text: $ispDialer)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 11))
                                }
                            }
                        }

                        HStack(spacing: 8) {
                            Button("复制节点配置") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(generatedStaticNodeSnippet, forType: .string)
                                exitFeedback = "已复制节点配置，下一步将同步生成分流规则"
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            if let exitFeedback {
                                Text(exitFeedback)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(palette.safe)
                            }
                        }
                    }
                    .padding(.top, 4)
                }

                // Card 2: Lock Current Proxy Exit
                selectableOptionCard(
                    active: exitMode == .lockCurrent,
                    icon: "lock.shield.fill",
                    iconColor: palette.safe,
                    title: "代理已切好稳定节点，锁定当前 IP",
                    subtitle: probe?.ip.map { "当前 \(CountryFlag.emoji(for: probe?.country)) \($0)\(quality.map { " · \($0.verdict)" } ?? "")" } ?? "暂未测到出口 IP，点右侧测速后可锁定"
                ) {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        exitMode = .lockCurrent
                    }
                } expandedContent: {
                    HStack(spacing: 8) {
                        if let ip = probe?.ip, !ip.isEmpty {
                            Text("点「下一步」会自动锁定为 \(ip) (\(probe?.country ?? "?"))，切换节点时即时提醒。")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.textSecondary)
                        } else {
                            Button("立即测当前出口") {
                                Task { await engine.runExitProbes() }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(.top, 2)
                }

                // Card 3: Skip for now
                selectableOptionCard(
                    active: exitMode == .skip,
                    icon: "arrow.uturn.right.circle",
                    iconColor: palette.warning,
                    title: "暂时没有 / 先跳过填写",
                    subtitle: "按你的实际情况选一项，后续可在首页顶部随时补填"
                ) {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        exitMode = .skip
                    }
                } expandedContent: {
                    VStack(alignment: .leading, spacing: 6) {
                        skipReasonRow(
                            choice: .skippedNoSensitiveAI,
                            title: "我不用 Claude 等对 IP 极敏感的应用",
                            note: "无需填写住宅 IP，首页也不会再提示补填。"
                        )
                        skipReasonRow(
                            choice: .skippedClaudeNotRegistered,
                            title: "打算用 Claude，但账号还没注册完成",
                            note: "建议：从注册阶段起就用固定住宅 ISP，可先跳过体验，买好后在首页顶部随时补填。"
                        )
                        skipReasonRow(
                            choice: .skippedLater,
                            title: "已在用 Claude，这次先不填",
                            note: "首页顶部会保留「补填出口 IP」快捷入口，随时点开即可继续。"
                        )
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
        }
    }

    private func skipReasonRow(choice: OnboardingExitIPChoice, title: String, note: String) -> some View {
        let selected = skipReason == choice
        return Button {
            skipReason = choice
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .font(.system(size: 12.5))
                        .foregroundStyle(selected ? palette.warning : palette.textMuted)
                    Text(title)
                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                }
                if selected {
                    Text(note)
                        .font(.system(size: 10.5))
                        .foregroundStyle(choice == .skippedClaudeNotRegistered ? palette.warning : palette.textSecondary)
                        .padding(.leading, 20)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? palette.warning.opacity(0.10) : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Step 2: Core Checklist (Only Pending Items Prominent)

    private var checklistStepView: some View {
        let coreItems = (engine.healthReport?.items ?? []).filter { !$0.isAdvisory }
        let pendingItems = coreItems.filter { !$0.passed || $0.points < $0.maxPoints }
        let passedItems = coreItems.filter { $0.passed && $0.points == $0.maxPoints }

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(pendingItems.isEmpty ? "核心防护已全部达标" : "还差 \(pendingItems.count) 项未达标")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                        Text(pendingItems.isEmpty ? "可以直接进入下一步生成分流规则。" : "已达标的已自动收起，点下面按钮逐项补齐即可（改完自动刷新）。")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                    Button {
                        Task {
                            await engine.refreshSample()
                            await engine.runExitProbes()
                            await engine.runHealthAudit()
                        }
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if pendingItems.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(palette.safe)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("当前核心环境已就绪")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(palette.textPrimary)
                            Text("所有关键防漏与系统保护均已通过。")
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.textSecondary)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .liquidGlassCard(accent: palette.safe, tint: palette.safe.opacity(0.08), cornerRadius: 12)
                } else {
                    VStack(spacing: 9) {
                        ForEach(pendingItems) { item in
                            pendingChecklistCard(item)
                        }
                    }
                }

                if !passedItems.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                showPassedItems.toggle()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(palette.safe)
                                Text("已达标 \(passedItems.count) 项")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(palette.textPrimary)
                                Spacer()
                                Image(systemName: showPassedItems ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(palette.textMuted)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .liquidGlassCard(cornerRadius: 10)
                        }
                        .buttonStyle(.plain)

                        if showPassedItems {
                            VStack(spacing: 4) {
                                ForEach(passedItems) { item in
                                    HStack(spacing: 8) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 11))
                                            .foregroundStyle(palette.safe)
                                        Text(item.title)
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(palette.textPrimary)
                                        Spacer()
                                        Text(item.detail)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(palette.textSecondary)
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 5)
                                }
                            }
                            .padding(.vertical, 4)
                            .liquidGlassCard(cornerRadius: 10)
                        }
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
        }
    }

    private func pendingChecklistCard(_ item: HealthCheckItem) -> some View {
        let isWarningOnly = item.passed && item.points < item.maxPoints
        let color = isWarningOnly ? palette.warning : palette.danger

        return HStack(spacing: 12) {
            Image(systemName: isWarningOnly ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                .font(.system(size: 16))
                .foregroundStyle(color)

            VStack(alignment: .leading, spacing: 2.5) {
                Text(item.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Text(item.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            if let fixTitle = item.fixTitle, let fixAction = item.fixAction {
                Button(fixTitle) {
                    performFix(fixAction)
                }
                .buttonStyle(.borderedProminent)
                .tint(color)
                .controlSize(.small)
            }
        }
        .padding(12)
        .liquidGlassCard(accent: color, tint: color.opacity(0.06), cornerRadius: 12)
    }

    // MARK: - Step 3: Rules Generation & Handoff

    private var rulesStepView: some View {
        let selectedServices = selectedRuleServices
        let nodeName = resolvedPolicyName
        let generated = RuleGenerator.generate(
            format: ruleFormat,
            services: selectedServices,
            policyName: nodeName,
            perServicePolicies: [:],
            customApps: RuleGenerator.customApps(from: engine.settings, fallbackPolicy: nodeName)
        )
        let guide = RuleGenerator.guide(for: ruleFormat)
        let clientApp = RuleGenerator.detectedClientApp(for: ruleFormat)

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("生成规则并配置到代理客户端")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(palette.textPrimary)
                    Text("已按你勾选的 AI 工具与「\(nodeName)」节点生成规则，选一种方式完成配置：")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                }

                // Client format pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(RuleClientFormat.allCases) { fmt in
                            let active = ruleFormat == fmt
                            Button {
                                ruleFormat = fmt
                                ruleFeedback = nil
                                exportedRuleURL = nil
                            } label: {
                                HStack(spacing: 5) {
                                    ProxyClientIconView(format: fmt, size: 15)
                                    Text(fmt.rawValue)
                                }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: active ? .semibold : .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(active ? palette.tunnel.opacity(0.22) : palette.pillBg, in: Capsule())
                            .overlay(Capsule().strokeBorder(active ? palette.tunnel.opacity(0.55) : Color.clear, lineWidth: 0.7))
                            .foregroundStyle(active ? palette.textPrimary : palette.textSecondary)
                        }
                    }
                }

                // Option A: Self import
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("方式 1：自己导入（2 步生效）", systemImage: "doc.on.clipboard")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        Button(showRuleSource ? "收起代码" : "查看规则代码") {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                showRuleSource.toggle()
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.tunnel)
                    }

                    Text(guide.steps.first ?? "导入到当前代理客户端规则/模块")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if showRuleSource {
                        ScrollView {
                            Text(generated)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(palette.textPrimary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .padding(8)
                        }
                        .frame(height: 110)
                        .background(palette.pillBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }

                    HStack(spacing: 8) {
                        Button("复制规则") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(generated, forType: .string)
                            ruleFeedback = "已复制 \(ruleFormat.rawValue) 规则"
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.tunnel)
                        .controlSize(.small)

                        Button("导出文件") {
                            switch RuleGenerator.exportToDownloads(content: generated, format: ruleFormat) {
                            case .success(let url):
                                exportedRuleURL = url
                                ruleFeedback = "已保存至 下载/\(url.lastPathComponent)"
                            case .failure(let err):
                                ruleFeedback = err.localizedDescription
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if let clientApp {
                            Button {
                                openApp(at: clientApp.path)
                            } label: {
                                HStack(spacing: 4) {
                                    ProxyClientIconView(format: ruleFormat, size: 13)
                                    Text("打开 \(clientApp.name)")
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        if let exportedRuleURL {
                            Button("Finder 显示") {
                                NSWorkspace.shared.activateFileViewerSelecting([exportedRuleURL])
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.tunnel)
                        }
                    }
                }
                .padding(12)
                .liquidGlassCard(cornerRadius: 12)

                // Option B: AI Agent handoff
                VStack(alignment: .leading, spacing: 8) {
                    Label("方式 2：让 AI Agent 一键代配", systemImage: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)

                    Text("复制配置指令给 Claude Code / Cursor / Antigravity，自动帮你导入并复检。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary)

                    HStack(spacing: 8) {
                        Button {
                            let snippet = (exitMode == .manualISP && !ispHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                ? generatedStaticNodeSnippet
                                : nil
                            let prompt = AgentPromptBuilder.onboardingRulePrompt(
                                format: ruleFormat,
                                policyName: nodeName,
                                services: selectedServices,
                                exportedPath: exportedRuleURL?.path,
                                staticNodeSnippet: snippet,
                                health: engine.tunnelHealth
                            )
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(prompt, forType: .string)
                            copiedAgentPrompt = true
                            ruleFeedback = "已复制 Agent 一键代配指令"
                        } label: {
                            Label(copiedAgentPrompt ? "已复制，去粘贴给 Agent" : "复制 Agent 配置指令", systemImage: copiedAgentPrompt ? "checkmark" : "sparkles")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(copiedAgentPrompt ? palette.safe : palette.tunnel)
                        .controlSize(.small)

                        if let ruleFeedback {
                            Text(ruleFeedback)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(palette.safe)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .liquidGlassCard(cornerRadius: 12)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
        }
    }

    // MARK: - Step 4: Live Verification & Done

    private var verifyStepView: some View {
        let report = engine.healthReport
        let score = report?.score ?? 0
        let corePending = (report?.items ?? []).filter { !$0.isAdvisory && !$0.passed }
        let hasLeak = engine.snapshots.contains(where: {
            $0.hasDirectLeak || $0.hasWebRTCLeak || $0.geoViolationMessage != nil || $0.exitIPDriftMessage != nil
        })
        let isReady = !isVerifying && report != nil && corePending.isEmpty && score >= 85 && !hasLeak
        let needsLaterIP = (engine.settings.onboardingExitIPChoice == .skippedClaudeNotRegistered || engine.settings.onboardingExitIPChoice == .skippedLater)
            && engine.settings.expectedExitIP.isEmpty

        return VStack(spacing: 18) {
            Spacer()

            ZStack {
                if isVerifying {
                    Circle()
                        .stroke(palette.tunnel.opacity(verifyPulsePhase ? 0.0 : 0.42), lineWidth: 1.5)
                        .frame(width: 92, height: 92)
                        .scaleEffect(verifyPulsePhase ? 1.38 : 0.90)

                    Circle()
                        .stroke(palette.safe.opacity(verifyPulsePhase ? 0.0 : 0.28), lineWidth: 1.2)
                        .frame(width: 92, height: 92)
                        .scaleEffect(verifyPulsePhase ? 1.22 : 0.86)
                }

                Circle()
                    .stroke(palette.pillBg, lineWidth: 6)
                    .frame(width: 92, height: 92)

                if isVerifying {
                    Circle()
                        .trim(from: 0.06, to: 0.72)
                        .stroke(
                            AngularGradient(
                                colors: [palette.tunnel.opacity(0.06), palette.tunnel, palette.safe],
                                center: .center
                            ),
                            style: StrokeStyle(lineWidth: 6, lineCap: .round)
                        )
                        .frame(width: 92, height: 92)
                        .rotationEffect(.degrees(verifySpinAngle))
                } else {
                    Circle()
                        .trim(from: 0, to: CGFloat(score) / 100.0)
                        .stroke(isReady ? palette.safe : palette.warning, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 92, height: 92)
                        .animation(.spring(response: 0.55, dampingFraction: 0.82), value: score)
                }

                SelfAppIconView(size: 50, isAlert: false)
                    .scaleEffect(isVerifying ? (verifyPulsePhase ? 1.06 : 0.96) : 1.0)
                    .shadow(color: (isReady ? palette.safe : palette.tunnel).opacity(0.28), radius: isVerifying ? 10 : 6, y: 2)
                    .overlay(alignment: .bottomTrailing) {
                        if !isVerifying {
                            Image(systemName: isReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(isReady ? palette.safe : palette.warning)
                                .background(Circle().fill(palette.isDark ? Color.black.opacity(0.85) : Color.white).padding(1))
                                .offset(x: 6, y: 6)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
            }
            .frame(width: 118, height: 118)
            .onAppear {
                updateVerifyAnimations(active: isVerifying)
            }
            .onChange(of: isVerifying) { _, active in
                updateVerifyAnimations(active: active)
            }

            VStack(spacing: 6) {
                if !isVerifying {
                    HStack(spacing: 4) {
                        Text("安全评分")
                        Text("\(score)")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .contentTransition(.numericText())
                        Text("/ 100")
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isReady ? palette.safe : palette.warning)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3.5)
                    .liquidGlassPill(tint: (isReady ? palette.safe : palette.warning).opacity(0.14))
                    .transition(.scale.combined(with: .opacity))
                }

                Text(isVerifying ? "正在复检网络环境…" : (isReady ? "你的环境已符合要求" : "还差 \(corePending.count) 项待处理"))
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(palette.textPrimary)

                Text(
                    isVerifying
                        ? "核对代理通道、出口稳定性和防泄漏开关"
                        : (isReady ? "AI NetGuard 会在后台默默守护，防止直连或出口漂移。" : "可以点击下方按钮原地补齐，或先进入控制台。")
                )
                .font(.system(size: 12.5))
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            }

            if !isVerifying {
                if isReady {
                    HStack(spacing: 8) {
                        StatusBadge(text: engine.tunnelHealth.detectedProxyAppName ?? "代理在线", color: palette.safe, filled: true)
                        if !engine.settings.expectedExitIP.isEmpty {
                            StatusBadge(text: "出口已锁定 \(engine.settings.expectedExitIP)", color: palette.tunnel, filled: true)
                        }
                        if engine.settings.killSwitchEnabled {
                            StatusBadge(text: "断网保护已开", color: palette.safe, filled: true)
                        }
                    }

                    if needsLaterIP {
                        Text("提示：后续买好或切换住宅 IP 时，可在首页顶部随时一键补填。")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.warning)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .liquidGlassPill(tint: palette.warning.opacity(0.12))
                    }
                } else if !corePending.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(corePending.prefix(3)) { item in
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(palette.warning)
                                Text(item.title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(palette.textPrimary)
                                Spacer()
                                if let fixTitle = item.fixTitle, let fixAction = item.fixAction {
                                    Button(fixTitle) {
                                        performFix(fixAction)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .liquidGlassCard(cornerRadius: 10)
                        }
                    }
                    .frame(maxWidth: 460)
                }
            }

            Spacer()
        }
        .padding(.horizontal, 22)
    }

    // MARK: - Bottom Action Bar

    private var bottomActionBar: some View {
        HStack(spacing: 10) {
            if step != .scan {
                Button("上一步") {
                    if let prev = OnboardingStep(rawValue: step.rawValue - 1) {
                        navigate(to: prev)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            } else if engine.tunnelHealth.proxyPortOpen || engine.tunnelHealth.shadowrocketTunnelUp {
                Button("已配好稳定出口，直接查缺项 →") {
                    navigate(to: .checklist)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(palette.tunnel)
            }

            Spacer()

            switch step {
            case .scan:
                Button("下一步") {
                    navigate(to: .exitIP)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.tunnel)
                .controlSize(.regular)

            case .exitIP:
                Button("下一步") {
                    applyExitIPSelection()
                    navigate(to: .checklist)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.tunnel)
                .controlSize(.regular)

            case .checklist:
                Button("下一步：生成规则") {
                    navigate(to: .rules)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.tunnel)
                .controlSize(.regular)

            case .rules:
                Button("我配好了，验证环境 →") {
                    navigate(to: .verify)
                    Task { await runFinalVerification() }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.safe)
                .controlSize(.regular)

            case .verify:
                let report = engine.healthReport
                let corePending = (report?.items ?? []).filter { !$0.isAdvisory && !$0.passed }
                if !isVerifying && !corePending.isEmpty {
                    Button("先进入看板") {
                        markCompletedAndClose(openDashboard: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)

                    Button("重新验证") {
                        Task { await runFinalVerification() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.tunnel)
                    .controlSize(.regular)
                } else {
                    Button("开始使用") {
                        markCompletedAndClose(openDashboard: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.safe)
                    .controlSize(.regular)
                    .disabled(isVerifying)
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
    }

    // MARK: - Helpers & State Sync

    private func selectableOptionCard<Expanded: View>(
        active: Bool,
        icon: String,
        iconColor: Color,
        title: String,
        subtitle: String,
        onSelect: @escaping () -> Void,
        @ViewBuilder expandedContent: () -> Expanded
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onSelect) {
                HStack(spacing: 10) {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(iconColor)
                        .frame(width: 28, height: 28)
                        .background(iconColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Image(systemName: active ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(active ? iconColor : palette.textMuted)
                        .contentTransition(.symbolEffect(.replace))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if active {
                expandedContent()
            }
        }
        .padding(12)
        .liquidGlassCard(
            accent: active ? iconColor : nil,
            tint: active ? iconColor.opacity(0.06) : nil,
            cornerRadius: 12
        )
    }

    private func navigate(to target: OnboardingStep) {
        movingForward = target.rawValue >= step.rawValue
        step = target
    }

    private func syncInitialState() {
        step = router.requestedStep
        movingForward = true
        ruleFormat = RuleGenerator.detectedClientFormat(proxySource: engine.tunnelHealth.detectedProxySource)

        if !engine.settings.preferredProxyNodeName.isEmpty {
            ispNodeName = engine.settings.preferredProxyNodeName
        }

        switch engine.settings.onboardingExitIPChoice {
        case .manualISP:
            exitMode = .manualISP
        case .lockedCurrent:
            exitMode = .lockCurrent
        case .skippedNoSensitiveAI, .skippedClaudeNotRegistered, .skippedLater:
            exitMode = .skip
            skipReason = engine.settings.onboardingExitIPChoice
        case .unset:
            exitMode = !engine.settings.expectedExitIP.isEmpty ? .lockCurrent : .manualISP
        }

        if !didBootstrapApps && !engine.settings.isExistingConfiguredUser {
            didBootstrapApps = true
            let fm = FileManager.default
            var s = engine.settings
            var anyInstalled = false
            for idx in s.monitoredApps.indices {
                if let path = s.monitoredApps[idx].bundlePath, !path.isEmpty, fm.fileExists(atPath: path) {
                    anyInstalled = true
                    break
                }
            }
            if anyInstalled {
                for idx in s.monitoredApps.indices {
                    let installed: Bool
                    if let path = s.monitoredApps[idx].bundlePath, !path.isEmpty {
                        installed = fm.fileExists(atPath: path)
                    } else {
                        installed = false
                    }
                    s.monitoredApps[idx].enabled = installed || s.monitoredApps[idx].id == "claude"
                }
                engine.updateSettings(s)
            }
        }

        if step == .verify {
            Task { await runFinalVerification() }
        } else {
            Task { await rescanEnvironment() }
        }
    }

    private func rescanEnvironment() async {
        isScanning = true
        await engine.refreshSample()
        await engine.runExitProbes()
        await engine.runHealthAudit()
        if step == .scan && router.requestedStep == .scan {
            ruleFormat = RuleGenerator.detectedClientFormat(proxySource: engine.tunnelHealth.detectedProxySource)
        }
        isScanning = false
    }

    private func runFinalVerification() async {
        isVerifying = true
        await engine.refreshSample()
        await engine.runExitProbes()
        await engine.runHealthAudit()
        isVerifying = false
    }

    private func updateVerifyAnimations(active: Bool) {
        if active {
            verifySpinAngle = 0
            verifyPulsePhase = false
            withAnimation(.linear(duration: 1.15).repeatForever(autoreverses: false)) {
                verifySpinAngle = 360
            }
            withAnimation(.easeOut(duration: 1.45).repeatForever(autoreverses: false)) {
                verifyPulsePhase = true
            }
        } else {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                verifySpinAngle = 0
                verifyPulsePhase = false
            }
        }
    }

    private func toggleAppEnabled(_ id: String) {
        var s = engine.settings
        guard let idx = s.monitoredApps.firstIndex(where: { $0.id == id }) else { return }
        let currentlyOn = s.monitoredApps[idx].enabled
        let enabledCount = s.monitoredApps.filter(\.enabled).count
        if currentlyOn && enabledCount <= 1 {
            return
        }
        s.monitoredApps[idx].enabled.toggle()
        engine.updateSettings(s)
        Task { await engine.runHealthAudit() }
    }

    private func applyExitIPSelection() {
        var s = engine.settings
        switch exitMode {
        case .manualISP:
            let node = ispNodeName.trimmingCharacters(in: .whitespacesAndNewlines)
            s.preferredProxyNodeName = node.isEmpty ? "住宅出口" : node
            let host = ispHost.trimmingCharacters(in: .whitespacesAndNewlines)
            if isIPAddress(host) {
                s.expectedExitIP = host
                if s.expectedExitCountry.isEmpty, let c = engine.claudeProbe?.country ?? engine.generalProbe?.country {
                    s.expectedExitCountry = c
                }
            } else if let currentIP = (engine.claudeProbe ?? engine.generalProbe)?.ip, !currentIP.isEmpty, s.expectedExitIP.isEmpty {
                s.expectedExitIP = currentIP
                s.expectedExitCountry = (engine.claudeProbe ?? engine.generalProbe)?.country ?? s.expectedExitCountry
            }
            s.onboardingExitIPChoice = .manualISP
            engine.updateSettings(s)

        case .lockCurrent:
            let probe = engine.claudeProbe ?? engine.generalProbe
            if let ip = probe?.ip, !ip.isEmpty {
                s.expectedExitIP = ip
            }
            if let c = probe?.country, !c.isEmpty {
                s.expectedExitCountry = c
            }
            s.onboardingExitIPChoice = .lockedCurrent
            engine.updateSettings(s)

        case .skip:
            s.onboardingExitIPChoice = skipReason
            engine.updateSettings(s)
        }
        Task { await engine.runHealthAudit() }
    }

    private func performFix(_ action: HealthFixAction) {
        switch action {
        case .jumpToRules:
            navigate(to: .rules)
        case .jumpToLeakSessions:
            markCompletedAndClose(openDashboard: true)
        case .openProxySettings:
            SettingsWindowController.shared.show(engine: engine, section: .protectionAndProxy)
        case .openAppsSettings:
            SettingsWindowController.shared.show(engine: engine, section: .apps)
        case .openKillSwitchSettings:
            SettingsWindowController.shared.show(engine: engine, section: .protectionAndProxy)
        default:
            engine.applyHealthFix(action)
        }
    }

    private func markCompletedAndClose(openDashboard: Bool) {
        var s = engine.settings
        if !s.onboardingCompleted {
            s.onboardingCompleted = true
            engine.updateSettings(s)
        }
        onClose()
        if openDashboard {
            DashboardWindowController.shared.show(engine: engine)
        }
    }

    private func openApp(at path: String) {
        NSWorkspace.shared.openApplication(
            at: URL(fileURLWithPath: path),
            configuration: NSWorkspace.OpenConfiguration(),
            completionHandler: nil
        )
    }

    private var selectedRuleServices: Set<RuleServiceGroup> {
        var out = Set<RuleServiceGroup>()
        for app in engine.settings.monitoredApps where app.enabled {
            if let group = app.builtInRuleServiceGroup {
                out.insert(group)
            }
        }
        if out.isEmpty {
            out = [.claude, .openai, .cursor]
        }
        return out
    }

    private var resolvedPolicyName: String {
        if exitMode == .manualISP {
            let t = ispNodeName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        let saved = engine.settings.preferredProxyNodeName.trimmingCharacters(in: .whitespacesAndNewlines)
        return saved.isEmpty ? "PROXY" : saved
    }

    private var generatedStaticNodeSnippet: String {
        let name = ispNodeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "住宅出口" : ispNodeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = ispHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "你的住宅IP" : ispHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = ispPort.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "1080" : ispPort.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = ispUser.trimmingCharacters(in: .whitespacesAndNewlines)
        let pass = ispPass.trimmingCharacters(in: .whitespacesAndNewlines)
        let dialer = ispDialer.trimmingCharacters(in: .whitespacesAndNewlines)

        switch ruleFormat {
        case .clash:
            var lines = [
                "proxies:",
                "  - name: \"\(name)\"",
                "    type: \(ispProto)",
                "    server: \(host)",
                "    port: \(port)"
            ]
            if !user.isEmpty { lines.append("    username: \"\(user)\"") }
            if !pass.isEmpty { lines.append("    password: \"\(pass)\"") }
            if ispProto == "socks5" { lines.append("    udp: true") }
            if ispUseRelay && !dialer.isEmpty { lines.append("    dialer-proxy: \"\(dialer)\"") }
            return lines.joined(separator: "\n")
        case .surge:
            var parts = [
                "\(name) = \(ispProto)",
                host,
                port
            ]
            if !user.isEmpty { parts.append("username=\(user)") }
            if !pass.isEmpty { parts.append("password=\(pass)") }
            if ispUseRelay && !dialer.isEmpty { parts.append("underlying-proxy=\(dialer)") }
            return "[Proxy]\n" + parts.joined(separator: ", ")
        default:
            let auth = (!user.isEmpty || !pass.isEmpty) ? "\(user):\(pass)@" : ""
            let remarks = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
            return "\(ispProto)://\(auth)\(host):\(port)#\(remarks)"
        }
    }

    private func parseStaticIPQuick(_ raw: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        if s.contains("://"), let url = URL(string: s), let host = url.host {
            ispProto = (url.scheme?.lowercased().hasPrefix("http") == true) ? "http" : "socks5"
            ispHost = host
            if let port = url.port { ispPort = String(port) }
            ispUser = url.user ?? ""
            ispPass = url.password ?? ""
            return
        }
        let parts = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count >= 2 {
            ispHost = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            ispPort = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if parts.count >= 3 { ispUser = parts[2].trimmingCharacters(in: .whitespacesAndNewlines) }
            if parts.count >= 4 { ispPass = parts[3...].joined(separator: ":").trimmingCharacters(in: .whitespacesAndNewlines) }
        }
    }

    private func isIPAddress(_ candidate: String) -> Bool {
        IPv4Address(candidate) != nil || IPv6Address(candidate) != nil
    }
}

/// Slim single-row banner surfaced on Dashboard/Popover only when exit IP is pending or core audit items need attention.
struct OnboardingStatusStrip: View {
    @ObservedObject var engine: MonitorEngine
    @Environment(\.appPalette) private var palette
    var fromPopover: Bool = false

    private var promptInfo: (text: String, buttonTitle: String, targetStep: OnboardingStep, tint: Color)? {
        let s = engine.settings
        let needsIPReminder = (s.onboardingExitIPChoice == .skippedClaudeNotRegistered || s.onboardingExitIPChoice == .skippedLater)
            && s.expectedExitIP.isEmpty
        if needsIPReminder {
            return ("未设置稳定住宅出口 IP", "去补填 →", .exitIP, palette.warning)
        }

        if let rep = engine.healthReport {
            let pendingCount = rep.items.filter { !$0.isAdvisory && (!$0.passed || $0.points < $0.maxPoints) }.count
            if pendingCount > 0 {
                return ("还有 \(pendingCount) 项防护待补齐", "去处理 →", .checklist, palette.tunnel)
            }
        }

        if !s.isExistingConfiguredUser {
            return ("快速配好稳定出口与防漏规则", "开始引导 →", .scan, palette.tunnel)
        }

        return nil
    }

    var body: some View {
        if let info = promptInfo {
            HStack(spacing: 8) {
                Image(systemName: info.targetStep == .exitIP ? "house.and.flag.fill" : "wand.and.stars")
                    .font(.system(size: fromPopover ? 11.5 : 13, weight: .semibold))
                    .foregroundStyle(info.tint)

                Text(info.text)
                    .font(.system(size: fromPopover ? 11 : 12, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button(info.buttonTitle) {
                    if fromPopover {
                        OnboardingWindowController.shared.showFromPopover(engine: engine, initialStep: info.targetStep)
                    } else {
                        OnboardingWindowController.shared.show(engine: engine, initialStep: info.targetStep)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(info.tint)
                .controlSize(.mini)
            }
            .padding(.horizontal, fromPopover ? 10 : 12)
            .padding(.vertical, fromPopover ? 6.5 : 8)
            .liquidGlassCard(accent: info.tint, tint: info.tint.opacity(0.08), cornerRadius: 10)
        }
    }
}
