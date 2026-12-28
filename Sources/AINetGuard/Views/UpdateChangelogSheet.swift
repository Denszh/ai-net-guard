import AppKit
import SwiftUI

struct GitHubIconView: View {
    var size: CGFloat = 13

    var body: some View {
        GitHubOctocatShape()
            .fill(Color.primary)
            .frame(width: size, height: size)
            .accessibilityLabel("GitHub")
    }
}

private struct GitHubOctocatShape: Shape {
    func path(in rect: CGRect) -> Path {
        // Normalized 24x24 GitHub Octocat mark path
        let sx = rect.width / 24.0
        let sy = rect.height / 24.0
        var p = Path()
        p.move(to: CGPoint(x: 12 * sx, y: 0.5 * sy))
        p.addCurve(
            to: CGPoint(x: 0.5 * sx, y: 12.1 * sy),
            control1: CGPoint(x: 5.37 * sx, y: 0.5 * sy),
            control2: CGPoint(x: 0.5 * sx, y: 5.55 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 8.35 * sx, y: 23.1 * sy),
            control1: CGPoint(x: 0.5 * sx, y: 17.3 * sy),
            control2: CGPoint(x: 3.85 * sx, y: 21.65 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 9.15 * sx, y: 22.4 * sy),
            control1: CGPoint(x: 8.95 * sx, y: 23.2 * sy),
            control2: CGPoint(x: 9.15 * sx, y: 22.85 * sy)
        )
        p.addLine(to: CGPoint(x: 9.15 * sx, y: 20.15 * sy))
        p.addCurve(
            to: CGPoint(x: 5.55 * sx, y: 18.6 * sy),
            control1: CGPoint(x: 6.0 * sx, y: 20.85 * sy),
            control2: CGPoint(x: 5.55 * sx, y: 18.6 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 4.3 * sx, y: 16.95 * sy),
            control1: CGPoint(x: 5.0 * sx, y: 17.2 * sy),
            control2: CGPoint(x: 4.3 * sx, y: 16.95 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 4.4 * sx, y: 16.45 * sy),
            control1: CGPoint(x: 3.3 * sx, y: 16.25 * sy),
            control2: CGPoint(x: 4.4 * sx, y: 16.45 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 6.15 * sx, y: 17.65 * sy),
            control1: CGPoint(x: 5.5 * sx, y: 16.55 * sy),
            control2: CGPoint(x: 6.15 * sx, y: 17.65 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 9.25 * sx, y: 18.4 * sy),
            control1: CGPoint(x: 7.2 * sx, y: 19.45 * sy),
            control2: CGPoint(x: 8.85 * sx, y: 18.9 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 9.95 * sx, y: 16.8 * sy),
            control1: CGPoint(x: 9.35 * sx, y: 17.65 * sy),
            control2: CGPoint(x: 9.65 * sx, y: 17.1 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 4.8 * sx, y: 11.2 * sy),
            control1: CGPoint(x: 7.4 * sx, y: 16.5 * sy),
            control2: CGPoint(x: 4.8 * sx, y: 15.5 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 6.0 * sx, y: 7.95 * sy),
            control1: CGPoint(x: 4.8 * sx, y: 9.95 * sy),
            control2: CGPoint(x: 5.25 * sx, y: 8.9 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 6.1 * sx, y: 4.75 * sy),
            control1: CGPoint(x: 5.85 * sx, y: 7.65 * sy),
            control2: CGPoint(x: 5.45 * sx, y: 6.45 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 9.25 * sx, y: 5.95 * sy),
            control1: CGPoint(x: 6.1 * sx, y: 4.75 * sy),
            control2: CGPoint(x: 7.1 * sx, y: 4.45 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 14.75 * sx, y: 5.95 * sy),
            control1: CGPoint(x: 11.1 * sx, y: 5.45 * sy),
            control2: CGPoint(x: 12.9 * sx, y: 5.45 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 17.9 * sx, y: 4.75 * sy),
            control1: CGPoint(x: 16.9 * sx, y: 4.45 * sy),
            control2: CGPoint(x: 17.9 * sx, y: 4.75 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 18.0 * sx, y: 7.95 * sy),
            control1: CGPoint(x: 18.55 * sx, y: 6.45 * sy),
            control2: CGPoint(x: 18.15 * sx, y: 7.65 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 19.2 * sx, y: 11.2 * sy),
            control1: CGPoint(x: 18.75 * sx, y: 8.9 * sy),
            control2: CGPoint(x: 19.2 * sx, y: 9.95 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 14.0 * sx, y: 16.8 * sy),
            control1: CGPoint(x: 19.2 * sx, y: 15.5 * sy),
            control2: CGPoint(x: 16.6 * sx, y: 16.5 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 14.85 * sx, y: 19.0 * sy),
            control1: CGPoint(x: 14.4 * sx, y: 17.15 * sy),
            control2: CGPoint(x: 14.85 * sx, y: 17.9 * sy)
        )
        p.addLine(to: CGPoint(x: 14.85 * sx, y: 22.4 * sy))
        p.addCurve(
            to: CGPoint(x: 15.65 * sx, y: 23.1 * sy),
            control1: CGPoint(x: 14.85 * sx, y: 22.85 * sy),
            control2: CGPoint(x: 15.05 * sx, y: 23.2 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 23.5 * sx, y: 12.1 * sy),
            control1: CGPoint(x: 20.15 * sx, y: 21.65 * sy),
            control2: CGPoint(x: 23.5 * sx, y: 17.3 * sy)
        )
        p.addCurve(
            to: CGPoint(x: 12 * sx, y: 0.5 * sy),
            control1: CGPoint(x: 23.5 * sx, y: 5.55 * sy),
            control2: CGPoint(x: 18.63 * sx, y: 0.5 * sy)
        )
        p.closeSubpath()
        return p
    }
}

struct UpdateChangelogSheet: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.appPalette) private var palette
    @ObservedObject private var updater = UpdateManager.shared
    @ObservedObject private var starStore = StarPromptStore.shared

    let activeProxyHost: String?
    let activeProxyPort: Int?
    var compact: Bool = true
    var onDismiss: () -> Void

    @State private var showHistoryVersions: Bool = false

    private var summary: UpdateChangelogSummary {
        updater.changelogSummary(includeHistory: showHistoryVersions)
    }

    private var hasUpdate: Bool {
        updater.availableUpdate != nil
    }

    private var headerTitle: String {
        switch updater.state {
        case .checking:
            return "正在检查更新…"
        case .error:
            return hasUpdate ? "更新到 v\(summary.toVersion)" : "检查更新失败"
        default:
            return hasUpdate ? "更新到 v\(summary.toVersion)" : "当前已是最新 v\(UpdateManager.currentVersion)"
        }
    }

    private var headerSubtitle: String {
        if hasUpdate {
            return summary.versionCount > 1 ? "自 v\(UpdateManager.currentVersion) 以来的更新内容" : "本次更新内容"
        }
        return showHistoryVersions ? "近期版本记录" : "当前版本内容"
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Text(L10n.t(headerTitle))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)

                if case .checking = updater.state {
                    ProgressView()
                        .controlSize(.mini)
                }

                Text(L10n.t(headerSubtitle))
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)

                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)

            Divider().opacity(0.22)

            // Scrollable Changelog Body
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Text(L10n.t(
                            hasUpdate
                                ? (summary.versionCount > 1 ? "\(summary.versionCount) 个版本 · \(summary.versionRangeText)" : "版本 v\(summary.toVersion)")
                                : (showHistoryVersions ? "近期 \(summary.versionCount) 个版本 · \(summary.versionRangeText)" : "版本 v\(UpdateManager.currentVersion)")
                        ))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted)

                        Spacer()

                        if !hasUpdate {
                            Button(L10n.t(showHistoryVersions ? "仅看当前版本" : "查看更早版本")) {
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    showHistoryVersions.toggle()
                                }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.tunnel)
                        }
                    }

                    statusBanner

                    ForEach(UpdateChangelogCategory.allCases, id: \.self) { category in
                        let catItems = summary.items(for: category)
                        if !catItems.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 7) {
                                    Text(L10n.t(category.rawValue))
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(palette.textPrimary)
                                    Text("\(catItems.count)")
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(palette.textMuted)
                                }

                                VStack(alignment: .leading, spacing: 7) {
                                    ForEach(catItems) { item in
                                        HStack(alignment: .top, spacing: 8) {
                                            Text("•")
                                                .font(.system(size: 12, weight: .bold))
                                                .foregroundStyle(palette.textSecondary)
                                                .padding(.top, 0.5)

                                            Text(formattedItemText(item.text, version: item.version, showVersionTag: summary.versionCount > 1))
                                                .font(.system(size: 12))
                                                .lineSpacing(3)
                                                .fixedSize(horizontal: false, vertical: true)
                                                .textSelection(.enabled)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider().opacity(0.22)

            // Footer
            HStack(spacing: 10) {
                Button {
                    let targetURL = updater.availableUpdate?.htmlURL ?? UpdateManager.releasesURL
                    NSWorkspace.shared.open(targetURL)
                } label: {
                    HStack(spacing: 5) {
                        GitHubIconView(size: 12)
                        Text("GitHub 查看")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(palette.textSecondary)
                }
                .buttonStyle(.plain)
                .help("在浏览器中打开 GitHub Release 页面")

                Button {
                    starStore.markStarredAndOpenRepo()
                } label: {
                    HStack(spacing: 4) {
                        if starStore.isStarring {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: starStore.isStarred ? "star.fill" : "star")
                                .font(.system(size: 10.5))
                                .foregroundStyle(palette.warning)
                        }
                        Text(L10n.t(starStore.isStarring ? "点亮中…" : (starStore.isStarred ? "感谢 Star" : "点个 Star")))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(starStore.isStarring || starStore.isStarred)
                .help(L10n.t(starStore.isStarred ? "已点亮 Star，感谢支持" : "通过本机 GitHub CLI 自动点亮或打开 GitHub 仓库"))

                Spacer()

                Button(L10n.t(hasUpdate ? "稍后" : "关闭")) {
                    onDismiss()
                }
                .controlSize(.regular)

                primaryActionButton
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: compact ? 404 : 500, height: compact ? 450 : 490)
        .background(PopoverBackdrop().ignoresSafeArea())
    }

    @ViewBuilder
    private var statusBanner: some View {
        switch updater.state {
        case .downloading(let progress, let rel):
            VStack(alignment: .leading, spacing: 5) {
                ProgressView(value: progress)
                    .tint(palette.tunnel)
                Text("正在下载 \(rel.tagName) 安装包并准备校验 SHA-256… \(Int((progress * 100).rounded()))%")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.tunnel)
            }
            .padding(10)
            .background(palette.tunnel.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

        case .readyToInstall(let rel):
            HStack(spacing: 7) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.safe)
                Text("新版本 \(rel.tagName) 已在后台下载并完成 SHA-256 校验，点击「立即重启更新」即可生效（或退出应用时自动替换）。")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.safe.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

        case .installing:
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text("SHA-256 校验通过，正在安装并准备自动重启…")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.safe)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.safe.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

        case .error(let msg):
            Text("⚠ \(msg)")
                .font(.system(size: 11))
                .foregroundStyle(palette.danger)
                .fixedSize(horizontal: false, vertical: true)
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.danger.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var primaryActionButton: some View {
        switch updater.state {
        case .available:
            Button("更新并重启") {
                Task {
                    await updater.downloadAndInstallUpdate(
                        proxyHost: activeProxyHost,
                        proxyPort: activeProxyPort
                    )
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(red: 0.41, green: 0.45, blue: 0.89))

        case .downloading(let progress, _):
            Button("下载中 \(Int((progress * 100).rounded()))%") {}
                .buttonStyle(.borderedProminent)
                .disabled(true)

        case .readyToInstall:
            Button("立即重启更新") {
                updater.installStagedAndRelaunch()
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.safe)

        case .installing:
            Button("正在安装…") {}
                .buttonStyle(.borderedProminent)
                .disabled(true)

        case .checking:
            Button("检查中…") {}
                .buttonStyle(.bordered)
                .disabled(true)

        case .error:
            Button(L10n.t(hasUpdate ? "重试升级" : "重试检查")) {
                Task {
                    if hasUpdate {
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
            }
            .buttonStyle(.borderedProminent)

        case .upToDate, .idle:
            Button("检查更新") {
                Task {
                    await updater.checkForUpdates(
                        manual: true,
                        includePrerelease: engine.settings.receiveBetaUpdates,
                        proxyHost: activeProxyHost,
                        proxyPort: activeProxyPort
                    )
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.tunnel)
        }
    }

    private func formattedItemText(_ text: String, version: String, showVersionTag: Bool) -> AttributedString {
        var result = AttributedString()
        let parts = L10n.t(text).split(separator: "`", omittingEmptySubsequences: false)
        for (idx, part) in parts.enumerated() {
            let isMatchedCode = (idx % 2 == 1) && (idx < parts.count - 1) && part.count <= 36
            var seg = AttributedString(isMatchedCode ? String(part) : (idx % 2 == 1 ? "`" + String(part) : String(part)))
            if isMatchedCode {
                seg.font = .system(size: 11, weight: .medium, design: .monospaced)
                seg.foregroundColor = palette.textPrimary
                seg.backgroundColor = palette.isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.08)
            } else {
                seg.foregroundColor = palette.textPrimary
            }
            result += seg
        }

        if showVersionTag {
            var verTag = AttributedString("  v\(version)")
            verTag.font = .system(size: 11, design: .monospaced)
            verTag.foregroundColor = palette.textMuted
            result += verTag
        }
        return result
    }
}

struct IssueFeedbackSheet: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.appPalette) private var palette
    var onDismiss: () -> Void

    @State private var kind: FeedbackKind = .bug
    @State private var titleText: String = ""
    @State private var emailText: String = ""
    @State private var detailText: String = ""
    @State private var includeDiagnostics: Bool = true
    @State private var copiedFeedback: Bool = false

    private var sanitizedDiag: String {
        IssueFeedbackBuilder.buildSanitizedDiagnostics(engine: engine)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "envelope")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.tunnel)
                Text("反馈问题与建议")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider().opacity(0.22)

            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("类型")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                        Picker("", selection: $kind) {
                            ForEach(FeedbackKind.allCases) { item in
                                Text(L10n.t(item.rawValue)).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("标题")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                        TextField("简单描述遇到的问题", text: $titleText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("联系邮箱（选填）")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                        TextField("留下邮箱，问题修复后可发邮件通知你", text: $emailText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("详细说明")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                        ZStack(alignment: .topLeading) {
                            TextEditor(text: $detailText)
                                .font(.system(size: 11.5))
                                .scrollContentBackground(.hidden)
                                .padding(6)
                                .frame(minHeight: 84, maxHeight: 110)
                                .background(
                                    (palette.isDark ? Color.black : Color.white).opacity(palette.isDark ? 0.28 : 0.72),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(palette.isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.12), lineWidth: 0.7)
                                )
                            if detailText.isEmpty {
                                Text("问题现象、复现步骤或使用的代理软件…")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.textMuted)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 10)
                                    .allowsHitTesting(false)
                            }
                        }
                    }

                    Toggle("附带基础环境信息（不含 IP 与账号）", isOn: $includeDiagnostics)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textPrimary)

                    if includeDiagnostics {
                        Text(L10n.t(sanitizedDiag))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(palette.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(
                                (palette.isDark ? Color.black : Color.white).opacity(palette.isDark ? 0.25 : 0.65),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .textSelection(.enabled)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }

            Divider().opacity(0.22)

            HStack(spacing: 8) {
                Button {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    let cleanEmail = emailText
                        .replacingOccurrences(of: "\r", with: " ")
                        .replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let emailSection = cleanEmail.isEmpty ? "" : "\n\n## 联系邮箱\n\(cleanEmail)"
                    let fullCopy = "## \(kind.titlePrefix)\(titleText.isEmpty ? "问题反馈" : titleText)\n\n\(IssueFeedbackBuilder.redactIPs(detailText))\(emailSection)\n\n\(sanitizedDiag)"
                    pb.setString(fullCopy, forType: .string)
                    copiedFeedback = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        copiedFeedback = false
                    }
                } label: {
                    Text(L10n.t(copiedFeedback ? "✓ 已复制" : "复制信息"))
                        .font(.system(size: 11))
                }
                .controlSize(.small)

                Spacer()

                Button("取消") {
                    onDismiss()
                }
                .controlSize(.regular)

                Button {
                    let url = IssueFeedbackBuilder.buildIssueURL(
                        kind: kind,
                        title: titleText,
                        detail: detailText,
                        diagnostics: includeDiagnostics ? sanitizedDiag : nil,
                        contactEmail: emailText
                    )
                    NSWorkspace.shared.open(url)
                    onDismiss()
                } label: {
                    HStack(spacing: 5) {
                        GitHubIconView(size: 11.5)
                        Text("去 GitHub 提交")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.tunnel)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 440, height: 505)
        .background(PopoverBackdrop().ignoresSafeArea())
    }
}
