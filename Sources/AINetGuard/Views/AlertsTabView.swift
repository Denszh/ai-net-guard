import AppKit
import SwiftUI

struct AlertsTabView: View {
    @EnvironmentObject var engine: MonitorEngine
    @Environment(\.appPalette) private var palette

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("异常告警 (\(engine.alerts.count))")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                Spacer()
                if !engine.alerts.isEmpty {
                    Button("复制") {
                        copyAlerts()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.tunnel)

                    Button("清空") {
                        engine.clearAlerts()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            Divider().opacity(0.20)

            if engine.alerts.isEmpty {
                Spacer()
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(palette.safe)
                    Text("一切正常")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("暂无直连泄漏或出口漂移记录")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(engine.alerts) { alert in
                            alertRow(alert)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
            }
        }
    }

    private func alertRow(_ alert: LeakAlert) -> some View {
        let color: Color = {
            switch alert.severity {
            case "leak": return palette.danger
            default: return palette.warning
            }
        }()
        let badgeTitle: String = {
            switch alert.severity {
            case "leak": return "直连泄漏"
            case "killswitch": return "断网保护"
            default: return "出口异常"
            }
        }()

        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                StatusBadge(text: badgeTitle, color: color, filled: true)
                Text(L10n.t(alert.appName))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Text(L10n.t(Self.dateFormatter.string(from: alert.timestamp)))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.textSecondary)
            }
            Text(L10n.t(alert.message))
                .font(.system(size: 11))
                .foregroundStyle(palette.textPrimary)
            Text("PID \(alert.pid) · \(alert.localEndpoint) → \(alert.remoteEndpoint)")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(palette.textSecondary)
        }
        .padding(9)
        .liquidGlassCard(accent: color, tint: color.opacity(0.09), cornerRadius: 10)
    }

    private func copyAlerts() {
        let text = engine.alerts.map {
            "[\(Self.dateFormatter.string(from: $0.timestamp))] [\($0.severity)] \($0.message)"
        }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()
}
