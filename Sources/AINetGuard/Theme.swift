import AppKit
import SwiftUI

enum AppThemeMode: String, Codable, CaseIterable, Identifiable {
    case darkGlass
    case system
    case lightGlass

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .darkGlass: return "深色玻璃"
        case .system: return "跟随系统"
        case .lightGlass: return "浅色玻璃"
        }
    }

    var preferredScheme: ColorScheme? {
        switch self {
        case .darkGlass: return .dark
        case .lightGlass: return .light
        case .system: return nil
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .darkGlass: return NSAppearance(named: .darkAqua)
        case .lightGlass: return NSAppearance(named: .aqua)
        case .system: return nil
        }
    }
}

enum GlassPanelStyle {
    static let width: CGFloat = 428
    static let height: CGFloat = 590
    static let minWidth: CGFloat = 428
    static let minHeight: CGFloat = 590
    static let maxWidth: CGFloat = 860
    static let maxHeight: CGFloat = 960
    static let resizeEdgeMargin: CGFloat = 6
    static let resizeCornerMargin: CGFloat = 14
    static let cornerRadius: CGFloat = 16
    static let menuBarGap: CGFloat = 6
    static let screenMargin: CGFloat = 8
    static let openDuration: TimeInterval = 0.18
    static let closeDuration: TimeInterval = 0.12
    static let openSlide: CGFloat = 8

    nonisolated static func clampedSize(_ size: NSSize, visibleFrame: NSRect? = nil) -> NSSize {
        let maxW = visibleFrame.map { max(minWidth, min(maxWidth, $0.width - screenMargin * 2)) } ?? maxWidth
        let maxH = visibleFrame.map { max(minHeight, min(maxHeight, $0.height - screenMargin * 2 - menuBarGap)) } ?? maxHeight
        let rawW = size.width.isFinite ? size.width : width
        let rawH = size.height.isFinite ? size.height : height
        return NSSize(
            width: min(max(rawW, minWidth), maxW).rounded(),
            height: min(max(rawH, minHeight), maxH).rounded()
        )
    }

    static let darkCardScrim = Color.black.opacity(0.34)
    static let lightCardScrim = Color.white.opacity(0.58)
    static let lightWindowCardScrim = Color.white.opacity(0.66)

    static let tabThumbShare: Double = 0.14
    static let selectionSlide: TimeInterval = 0.25

    static let lightDivider = Color.black.opacity(0.14)
    static let darkDivider = Color.white.opacity(0.12)

    static func glassTintOpacity(_ amount: Double) -> Double {
        let clamped = min(max(amount.isFinite ? amount : 0.45, 0), 1)
        return clamped * 0.78
    }

    static func tintOverlayColor(isDark: Bool, glassTint: Double) -> Color {
        let opacity = glassTintOpacity(glassTint)
        if isDark {
            return Color(red: 0.07, green: 0.09, blue: 0.13).opacity(opacity)
        } else {
            return Color(red: 0.98, green: 0.99, blue: 1.0).opacity(opacity)
        }
    }
}

enum AppMotion {
    static let snappy = Animation.spring(duration: 0.24, bounce: 0.0)
    static let smooth = Animation.spring(duration: 0.30, bounce: 0.0)
    static let gentle = Animation.spring(duration: 0.40, bounce: 0.06)
    static let tabFade = Animation.easeOut(duration: 0.14)
}

struct SpringPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.965 : 1.0)
            .opacity(configuration.isPressed ? 0.90 : 1.0)
            .animation(AppMotion.snappy, value: configuration.isPressed)
    }
}

struct AppPalette: Equatable {
    let isDark: Bool
    let cardFill: Color
    let cardStrokeTop: Color
    let cardStrokeBottom: Color
    let pillBg: Color
    let textPrimary: Color
    let textSecondary: Color
    let textMuted: Color
    let safe: Color
    let tunnel: Color
    let warning: Color
    let danger: Color
    let intranet: Color
    let tailscale: Color

    static let dark = AppPalette(
        isDark: true,
        cardFill: Color.black.opacity(0.34),
        cardStrokeTop: Color.white.opacity(0.22),
        cardStrokeBottom: Color.white.opacity(0.06),
        pillBg: Color.white.opacity(0.13),
        textPrimary: Color.white,
        textSecondary: Color(red: 0.86, green: 0.90, blue: 0.95),
        textMuted: Color(red: 0.64, green: 0.71, blue: 0.79),
        safe: Color(red: 0.37, green: 0.92, blue: 0.83),          // #5EEAD4 Teal
        tunnel: Color(red: 0.49, green: 0.83, blue: 0.99),        // #7DD3FC Sky
        warning: Color(red: 0.99, green: 0.83, blue: 0.30),       // #FCD34D Amber
        danger: Color(red: 0.99, green: 0.56, blue: 0.62),        // #FD8F9E Rose
        intranet: Color(red: 0.77, green: 0.71, blue: 0.99),      // #C4B5FD Violet
        tailscale: Color(red: 0.99, green: 0.73, blue: 0.45)      // #FDBA74 Peach
    )

    static let light = AppPalette(
        isDark: false,
        cardFill: Color.white.opacity(0.58),
        cardStrokeTop: Color.white.opacity(0.75),
        cardStrokeBottom: Color.black.opacity(0.08),
        pillBg: Color.white.opacity(0.50),
        textPrimary: Color(red: 0.04, green: 0.07, blue: 0.13),
        textSecondary: Color(red: 0.16, green: 0.21, blue: 0.28),
        textMuted: Color(red: 0.28, green: 0.33, blue: 0.41),
        safe: Color(red: 0.02, green: 0.42, blue: 0.35),
        tunnel: Color(red: 0.01, green: 0.33, blue: 0.53),
        warning: Color(red: 0.60, green: 0.20, blue: 0.07),
        danger: Color(red: 0.73, green: 0.11, blue: 0.11),
        intranet: Color(red: 0.43, green: 0.16, blue: 0.85),      // #6D28D9 Indigo
        tailscale: Color(red: 0.76, green: 0.25, blue: 0.05)      // #C2410C Burnt Orange
    )

    static func resolve(mode: AppThemeMode, systemScheme: ColorScheme) -> AppPalette {
        switch mode {
        case .darkGlass: return .dark
        case .lightGlass: return .light
        case .system: return systemScheme == .dark ? .dark : .light
        }
    }

    func color(for route: RouteKind) -> Color {
        switch route {
        case .proxyLock: return safe
        case .shadowrocketTUN: return tunnel
        case .aTrust: return intranet
        case .tailscale: return tailscale
        case .localIPC: return textSecondary
        case .directLeak: return danger
        case .unknown: return textMuted
        }
    }

    func color(for status: OverallStatus) -> Color {
        switch status {
        case .safe: return safe
        case .warning: return warning
        case .leak: return danger
        }
    }
}

private struct AppPaletteKey: EnvironmentKey {
    static let defaultValue: AppPalette = .dark
}

private struct InGlassPanelKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct GlassTintKey: EnvironmentKey {
    static let defaultValue: Double = 0.45
}

extension EnvironmentValues {
    var appPalette: AppPalette {
        get { self[AppPaletteKey.self] }
        set { self[AppPaletteKey.self] = newValue }
    }

    var inGlassPanel: Bool {
        get { self[InGlassPanelKey.self] }
        set { self[InGlassPanelKey.self] = newValue }
    }

    var glassTint: Double {
        get { self[GlassTintKey.self] }
        set { self[GlassTintKey.self] = newValue }
    }
}

enum ReducedTransparencySurface {
    static func window(isDark: Bool) -> Color {
        isDark ? Color(nsColor: .windowBackgroundColor) : Color(nsColor: .underPageBackgroundColor)
    }

    static func card(isDark: Bool) -> Color {
        isDark ? Color(nsColor: .underPageBackgroundColor) : Color(nsColor: .windowBackgroundColor)
    }

    static let cardEdge = Color(nsColor: .separatorColor)
}

/// Clean, loop-free AppKit visual-effect bridge (never mutates window appearance in updateNSView).
struct VisualEffectBackground: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    var cornerRadius: CGFloat = 0

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        if cornerRadius > 0 {
            view.wantsLayer = true
            view.layer?.cornerRadius = cornerRadius
            view.layer?.cornerCurve = .continuous
            view.layer?.masksToBounds = true
        }
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        if view.material != material {
            view.material = material
        }
        if view.blendingMode != .behindWindow {
            view.blendingMode = .behindWindow
        }
        if view.state != .active {
            view.state = .active
        }
        if cornerRadius > 0 {
            view.wantsLayer = true
            view.layer?.cornerRadius = cornerRadius
            view.layer?.cornerCurve = .continuous
            view.layer?.masksToBounds = true
        }
    }
}

/// Root backdrop for popover / dashboard / settings windows.
/// Inside the floating `GlassPanel`, returns `Color.clear` so the panel's single behind-window glass surface shines cleanly without double-layering.
struct PopoverBackdrop: View {
    @Environment(\.inGlassPanel) private var inGlassPanel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.appPalette) private var palette
    @Environment(\.glassTint) private var glassTint

    private var clampedTint: Double {
        min(max(glassTint.isFinite ? glassTint : 0.45, 0), 1)
    }

    var body: some View {
        if inGlassPanel {
            Color.clear
        } else if reduceTransparency {
            ReducedTransparencySurface.window(isDark: palette.isDark)
        } else {
            ZStack {
                VisualEffectBackground(material: .underWindowBackground)
                Rectangle()
                    .fill(GlassPanelStyle.tintOverlayColor(isDark: palette.isDark, glassTint: clampedTint))
            }
        }
    }
}

/// The floating panel's single behind-window glass surface.
/// Applied BEHIND content via `.background` rather than wrapping it, keeping light/dark text sharp and un-washed.
struct GlassPanelSurface: ViewModifier {
    let glassTint: Double
    let isDark: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: GlassPanelStyle.cornerRadius, style: .continuous)
        content
            .environment(\.inGlassPanel, true)
            .clipShape(shape)
            .background {
                if reduceTransparency {
                    shape.fill(ReducedTransparencySurface.window(isDark: isDark))
                } else {
                    ZStack {
                        VisualEffectBackground(
                            material: .underWindowBackground,
                            cornerRadius: GlassPanelStyle.cornerRadius
                        )
                        .clipShape(shape)
                        shape.fill(GlassPanelStyle.tintOverlayColor(isDark: isDark, glassTint: glassTint))
                        shape.strokeBorder(
                            (isDark ? Color.white : Color.black).opacity(isDark ? 0.16 : 0.10),
                            lineWidth: 0.5
                        )
                    }
                }
            }
    }
}

struct PanelDivider: View {
    @Environment(\.appPalette) private var palette
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(palette.isDark ? GlassPanelStyle.darkDivider : GlassPanelStyle.lightDivider)
            .frame(height: 1 / max(displayScale, 1))
    }
}

/// Airy translucent glass cards placed BEHIND content so card text renders at full opaque contrast.
struct LiquidGlassCardModifier: ViewModifier {
    @Environment(\.appPalette) private var palette
    @Environment(\.inGlassPanel) private var inGlassPanel
    @Environment(\.glassTint) private var glassTint
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var accentBorder: Color? = nil
    var tintFill: Color? = nil
    var cornerRadius: CGFloat = 12

    private var clampedTint: Double {
        min(max(glassTint.isFinite ? glassTint : 0.45, 0), 1)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            content
                .background(ReducedTransparencySurface.card(isDark: palette.isDark), in: shape)
                .overlay(shape.strokeBorder(ReducedTransparencySurface.cardEdge, lineWidth: 1))
        } else {
            let baseScrim: Color = palette.isDark
                ? Color.black.opacity(0.22 + clampedTint * 0.18)
                : Color.white.opacity((inGlassPanel ? 0.44 : 0.48) + clampedTint * 0.24)

            content
                .background {
                    ZStack {
                        shape.fill(baseScrim)
                        if let tintFill {
                            shape.fill(tintFill)
                        }
                    }
                }
                .overlay {
                    if let accentBorder {
                        shape.strokeBorder(accentBorder.opacity(0.60), lineWidth: 0.9)
                    } else {
                        shape.strokeBorder(
                            palette.isDark ? Color.white.opacity(0.14) : Color.white.opacity(0.75),
                            lineWidth: 0.6
                        )
                    }
                }
        }
    }
}

/// Clean adaptive capsule pill (avoids nesting `.glassEffect` inside `.glassEffect` cards, which renders murky).
struct LiquidGlassPillModifier: ViewModifier {
    @Environment(\.appPalette) private var palette
    var tint: Color? = nil

    func body(content: Content) -> some View {
        let fill = tint ?? (palette.isDark ? Color.white.opacity(0.15) : Color.white.opacity(0.62))
        content
            .background(fill, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(
                        palette.isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                        lineWidth: 0.5
                    )
            )
    }
}

extension View {
    func liquidGlassCard(accent: Color? = nil, tint: Color? = nil, cornerRadius: CGFloat = 12) -> some View {
        modifier(LiquidGlassCardModifier(accentBorder: accent, tintFill: tint, cornerRadius: cornerRadius))
    }

    func liquidGlassPill(tint: Color? = nil) -> some View {
        modifier(LiquidGlassPillModifier(tint: tint))
    }
}
