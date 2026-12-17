import AppKit
import Combine
import SwiftUI

@MainActor
final class OnboardingRouter: ObservableObject {
    static let shared = OnboardingRouter()
    @Published var requestedStep: OnboardingStep = .scan
    @Published var requestRevision: Int = 0
}

@MainActor
final class OnboardingWindowController {
    static let shared = OnboardingWindowController()

    private var window: NSWindow?
    private var host: NSHostingController<AnyView>?
    private var cancellables: Set<AnyCancellable> = []

    func showFromPopover(engine: MonitorEngine, initialStep: OnboardingStep = .scan) {
        let anchorRect = StatusItemController.shared?.panelScreenFrame
        StatusItemController.shared?.closePopover(preservingActivation: true)
        DispatchQueue.main.async {
            self.show(engine: engine, initialStep: initialStep, from: anchorRect)
        }
    }

    func show(engine: MonitorEngine, initialStep: OnboardingStep = .scan, from anchorRect: NSRect? = nil) {
        OnboardingRouter.shared.requestedStep = initialStep
        OnboardingRouter.shared.requestRevision &+= 1

        let isNew = (self.window == nil)
        let win = self.window ?? makeWindow(engine: engine)
        self.window = win

        syncAppearance(engine.settings.themeMode, on: win)

        if !isNew {
            let onClose: () -> Void = { [weak self] in
                guard let self else { return }
                self.close()
            }
            host?.rootView = AnyView(
                LocalizedRoot {
                    OnboardingWizardView(onClose: onClose)
                        .environmentObject(engine)
                }
            )
        }

        if !win.isVisible {
            center(win)
        }
        WindowMotion.presentSpring(win, from: anchorRect)
    }

    func close() {
        guard let win = window else { return }
        WindowMotion.dismissSpring(win)
    }

    private func makeWindow(engine: MonitorEngine) -> NSWindow {
        let onClose: () -> Void = { [weak self] in
            guard let self else { return }
            self.close()
        }
        let host = NSHostingController(
            rootView: AnyView(
                LocalizedRoot {
                    OnboardingWizardView(onClose: onClose)
                        .environmentObject(engine)
                }
            )
        )
        host.sizingOptions = []
        self.host = host

        let win = NSWindow(contentViewController: host)
        win.setContentSize(NSSize(width: 660, height: 560))
        win.minSize = NSSize(width: 620, height: 520)
        win.title = L10n.t("AI NetGuard 配置向导")
        win.styleMask = [.titled, .closable, .fullSizeContentView]
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isOpaque = false
        win.backgroundColor = .clear
        win.isReleasedWhenClosed = false
        syncAppearance(engine.settings.themeMode, on: win)

        cancellables.removeAll()
        engine.$settings
            .map(\.themeMode)
            .removeDuplicates()
            .sink { [weak self, weak win] mode in
                guard let self, let win else { return }
                self.syncAppearance(mode, on: win)
            }
            .store(in: &cancellables)

        return win
    }

    private func syncAppearance(_ mode: AppThemeMode, on win: NSWindow) {
        let desired = mode.nsAppearance
        if win.appearance?.name != desired?.name {
            win.appearance = desired
        }
    }

    private func center(_ win: NSWindow) {
        guard let screen = win.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        win.setFrameOrigin(NSPoint(
            x: visible.midX - win.frame.width / 2,
            y: visible.midY - win.frame.height / 2
        ))
    }
}
