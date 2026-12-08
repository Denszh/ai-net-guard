import AppKit
import Combine
import SwiftUI

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()

    private var window: NSWindow?
    private var host: NSHostingController<AnyView>?
    private var cancellables: Set<AnyCancellable> = []
    private var resizeObserver: NSObjectProtocol?

    func showFromPopover(engine: MonitorEngine, section: SettingsSection? = nil) {
        if let section {
            SettingsRouter.shared.selectedSection = section
        }
        StatusItemController.shared?.closePopover(preservingActivation: true)
        DispatchQueue.main.async {
            self.show(engine: engine, section: section)
        }
    }

    func show(engine: MonitorEngine, section: SettingsSection? = nil) {
        if let section {
            SettingsRouter.shared.selectedSection = section
        }
        let isNew = (self.window == nil)
        let win = self.window ?? makeWindow(engine: engine)
        self.window = win

        syncAppearance(engine.settings.themeMode, on: win)
        syncSize(for: engine.settings.settingsLayout, on: win, animate: false)

        if !isNew {
            host?.rootView = AnyView(SettingsWindowView().environmentObject(engine))
        }

        let firstShow = !win.isVisible
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        if firstShow {
            center(win)
        }
    }

    private func makeWindow(engine: MonitorEngine) -> NSWindow {
        let host = NSHostingController(rootView: AnyView(SettingsWindowView().environmentObject(engine)))
        self.host = host

        let initialSize = size(for: engine.settings.settingsLayout)
        let win = NSWindow(contentViewController: host)
        win.setContentSize(initialSize)
        win.title = "AI NetGuard 设置"
        win.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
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

        engine.$settings
            .map(\.settingsLayout)
            .removeDuplicates()
            .sink { [weak self, weak win] layout in
                guard let self, let win else { return }
                self.syncSize(for: layout, on: win, animate: win.isVisible)
            }
            .store(in: &cancellables)

        resizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: win,
            queue: .main
        ) { [weak self, weak win] _ in
            MainActor.assumeIsolated {
                guard let self, let win else { return }
                if let token = self.resizeObserver {
                    NotificationCenter.default.removeObserver(token)
                    self.resizeObserver = nil
                }
                self.center(win)
            }
        }

        return win
    }

    private func size(for layout: SettingsLayoutStyle) -> NSSize {
        switch layout {
        case .sidebar: return NSSize(width: 660, height: 520)
        case .singleColumn: return NSSize(width: 480, height: 580)
        }
    }

    private func syncAppearance(_ mode: AppThemeMode, on win: NSWindow) {
        let desired = mode.nsAppearance
        if win.appearance?.name != desired?.name {
            win.appearance = desired
        }
    }

    private func syncSize(for layout: SettingsLayoutStyle, on win: NSWindow, animate: Bool) {
        let target = size(for: layout)
        let current = win.contentLayoutRect.size
        guard abs(current.width - target.width) > 1 || abs(current.height - target.height) > 1 else { return }
        win.setContentSize(target)
        if animate {
            center(win)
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
