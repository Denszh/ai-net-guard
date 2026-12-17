import AppKit
import Combine
import SwiftUI

@MainActor
final class DashboardWindowController: NSObject, NSWindowDelegate {
    static let shared = DashboardWindowController()

    private var window: NSWindow?
    private var host: NSHostingController<AnyView>?
    private weak var engine: MonitorEngine?
    private var cancellables: Set<AnyCancellable> = []

    func showFromPopover(engine: MonitorEngine) {
        let anchorRect = StatusItemController.shared?.panelScreenFrame
        StatusItemController.shared?.closePopover(preservingActivation: true)
        DispatchQueue.main.async {
            self.show(engine: engine, from: anchorRect)
        }
    }

    func show(engine: MonitorEngine, from anchorRect: NSRect? = nil) {
        self.engine = engine
        let isNew = (self.window == nil)
        let win = self.window ?? makeWindow(engine: engine)
        self.window = win

        syncAppearance(engine.settings.themeMode, on: win)

        if !isNew {
            host?.rootView = AnyView(
                LocalizedRoot { DashboardWindowView().environmentObject(engine) }
            )
        }

        if !win.isVisible {
            center(win)
        }
        engine.setDashboardVisible(true)
        WindowMotion.presentSpring(win, from: anchorRect)
    }

    func windowWillClose(_ notification: Notification) {
        engine?.setDashboardVisible(false)
    }

    func windowDidMiniaturize(_ notification: Notification) {
        engine?.setDashboardVisible(false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        engine?.setDashboardVisible(true)
    }

    private func makeWindow(engine: MonitorEngine) -> NSWindow {
        let host = NSHostingController(rootView: AnyView(
            LocalizedRoot { DashboardWindowView().environmentObject(engine) }
        ))
        host.sizingOptions = []
        self.host = host

        let win = NSWindow(contentViewController: host)
        win.delegate = self
        win.setContentSize(NSSize(width: 920, height: 660))
        win.minSize = NSSize(width: 820, height: 600)
        win.contentMinSize = NSSize(width: 820, height: 600)
        win.title = L10n.t("AI NetGuard 控制台")
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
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
