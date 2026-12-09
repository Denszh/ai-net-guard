import AppKit
import Combine
import SwiftUI

private struct GlassPanelRootWrapper: View {
    @ObservedObject var engine: MonitorEngine
    @Environment(\.colorScheme) private var systemColorScheme

    private var palette: AppPalette {
        AppPalette.resolve(mode: engine.settings.themeMode, systemScheme: systemColorScheme)
    }

    var body: some View {
        PopoverRootView()
            .environmentObject(engine)
            .modifier(GlassPanelSurface(glassTint: engine.settings.glassTint, isDark: palette.isDark))
            .preferredColorScheme(engine.settings.themeMode.preferredScheme)
    }
}

@MainActor
final class StatusItemController: NSObject {
    static weak var shared: StatusItemController?

    private let engine: MonitorEngine
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private var glassPanel: GlassPanelPresenter?
    private var host: NSHostingController<AnyView>?
    private var cancellables: Set<AnyCancellable> = []
    private var lastStatusKey: String = ""

    init(engine: MonitorEngine) {
        self.engine = engine
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        StatusItemController.shared = self
        popover.behavior = .transient

#if HAS_MACOS27_SDK
        if #available(macOS 27.0, *) {
            let root = AnyView(GlassPanelRootWrapper(engine: engine))
            let host = NSHostingController(rootView: root)
            host.sizingOptions = []
            self.host = host

            let presenter = GlassPanelPresenter(contentViewController: host)
            presenter.onHidden = { [weak engine] in
                engine?.isPanelPinned = false
            }
            self.glassPanel = presenter
            statusItem.expandedInterfaceDelegate = self
        } else {
            setupLegacyPopover()
        }
#else
        setupLegacyPopover()
#endif

        syncAppearance(engine.settings.themeMode)
        updateStatusItemVisuals()

        engine.$settings
            .map(\.themeMode)
            .removeDuplicates()
            .sink { [weak self] mode in
                self?.syncAppearance(mode)
            }
            .store(in: &cancellables)

        engine.$isPanelPinned
            .removeDuplicates()
            .sink { [weak self] pinned in
                self?.glassPanel?.isPinned = pinned
                self?.popover.behavior = pinned ? .applicationDefined : .transient
            }
            .store(in: &cancellables)

        engine.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusItemVisuals()
            }
            .store(in: &cancellables)
    }

    private func setupLegacyPopover() {
        let root = AnyView(PopoverRootView().environmentObject(engine))
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        self.host = host

        popover.contentSize = NSSize(width: GlassPanelStyle.width, height: GlassPanelStyle.height)
        popover.contentViewController = host
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(toggleLegacyPopover(_:))
        }
    }

    var panelScreenFrame: NSRect? {
        glassPanel?.currentFrame ?? (popover.isShown ? popover.contentViewController?.view.window?.frame : nil)
    }

    func closePopover(preservingActivation: Bool = false) {
        if let glassPanel {
            glassPanel.close(preservingActivation: preservingActivation)
        } else if popover.isShown {
            popover.performClose(nil)
        }
    }

    func showPanel() {
        syncAppearance(engine.settings.themeMode)
        if let glassPanel {
            if let button = statusItem.button,
               let win = button.window,
               win.isVisible,
               button.bounds.width > 0 {
                if !glassPanel.isShown {
                    glassPanel.present(from: button)
                } else {
                    NSApp.activate(ignoringOtherApps: true)
                }
            } else {
                DashboardWindowController.shared.show(engine: engine)
            }
            return
        }

        if let button = statusItem.button,
           let win = button.window,
           win.isVisible,
           button.bounds.width > 0 {
            NSApp.activate(ignoringOtherApps: true)
            if !popover.isShown {
                popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            }
        } else {
            DashboardWindowController.shared.show(engine: engine)
        }
    }

    private func syncAppearance(_ mode: AppThemeMode) {
        let appearance = mode.nsAppearance
        glassPanel?.setAppearance(appearance)
        if popover.appearance?.name != appearance?.name {
            popover.appearance = appearance
        }
    }

    private func updateStatusItemVisuals() {
        guard let button = statusItem.button else { return }
        let frameIndex = engine.settings.menuBarDisplayMode.isAnimated ? engine.globeFrameIndex : 2
        let isAlert = engine.overallStatus == .leak || !engine.frozenApps.isEmpty
        let rawText = engine.menuBarLabelText
        let key = "\(frameIndex)|\(isAlert)|\(rawText)"
        guard key != lastStatusKey else { return }
        lastStatusKey = key

        button.image = MenuBarIconRenderer.image(frameIndex: frameIndex, isAlert: isAlert)
        if rawText.isEmpty {
            button.title = ""
            button.imagePosition = .imageOnly
        } else {
            let value = " \(rawText)"
            button.attributedTitle = NSAttributedString(
                string: value,
                attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
                ]
            )
            button.imagePosition = .imageLeft
        }
    }

    @objc private func toggleLegacyPopover(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
        } else if let button = statusItem.button {
            syncAppearance(engine.settings.themeMode)
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }
}

#if HAS_MACOS27_SDK
@available(macOS 27.0, *)
extension StatusItemController: @preconcurrency NSStatusItemExpandedInterfaceDelegate {
    func statusItem(_ item: NSStatusItem, didBegin session: NSStatusItemExpandedInterfaceSession) {
        guard item === statusItem, let glassPanel, let button = item.button else {
            session.cancel()
            return
        }
        if glassPanel.isShown {
            let wasPinned = glassPanel.isPinned
            engine.isPanelPinned = false
            glassPanel.isPinned = false
            glassPanel.dismiss()
            if wasPinned {
                session.cancel()
                return
            }
        }
        glassPanel.adopt(item, cancelSession: { session.cancel() })
        syncAppearance(engine.settings.themeMode)
        glassPanel.present(from: button)
    }

    func statusItemDidEndExpandedInterfaceSession(_ item: NSStatusItem, animated: Bool) {
        glassPanel?.sessionDidEnd(for: item)
    }
}
#endif
