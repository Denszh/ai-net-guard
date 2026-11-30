import AppKit
import SwiftUI

final class GlassPanel: NSPanel {
    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }

    var onPerformClose: ((Bool) -> Void)?
    override func performClose(_ sender: Any?) { onPerformClose?(false) }

    func closeForWindowHandoff() { onPerformClose?(true) }
}

/// Borderless transparent floating panel carrying a single `.regular` Liquid Glass surface,
/// driven by `NSStatusItem.expandedInterfaceDelegate` on macOS 27+ (matching Syrtis).
@MainActor
final class GlassPanelPresenter {
    private let panel = GlassPanel()
    private weak var anchor: NSStatusBarButton?
    private var cancelSession: (() -> Void)?
    private weak var sessionOwner: AnyObject?
    private var eventMonitors: [Any] = []
    private var generation = 0
    var previousApp: NSRunningApplication?
    var onHidden: (() -> Void)?
    var isPinned: Bool = false {
        didSet {
            panel.level = isPinned ? .floating : .popUpMenu
        }
    }

    var isShown: Bool { anchor != nil }
    var hasSession: Bool { cancelSession != nil }

    init(contentViewController: NSViewController) {
        panel.contentViewController = contentViewController
        panel.contentView?.wantsLayer = true
        if let layer = panel.contentView?.layer {
            layer.cornerRadius = GlassPanelStyle.cornerRadius
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
        }
        panel.onPerformClose = { [weak self] preservingActivation in
            self?.close(preservingActivation: preservingActivation)
        }
    }

    func setAppearance(_ appearance: NSAppearance?) {
        if panel.appearance?.name != appearance?.name {
            panel.appearance = appearance
        }
    }

    func adopt(_ owner: AnyObject, cancelSession: @escaping () -> Void) {
        sessionOwner = owner
        self.cancelSession = cancelSession
    }

    func close(preservingActivation: Bool = false) {
        if preservingActivation { previousApp = nil }
        if let cancelSession {
            cancelSession()
        } else {
            hide(restoringActivation: !preservingActivation)
        }
    }

    func sessionDidEnd(for owner: AnyObject) {
        guard owner === sessionOwner else { return }
        sessionOwner = nil
        cancelSession = nil
        if !isPinned && !Self.isScreenCaptureActive() {
            hide(restoringActivation: true)
        }
    }

    func dismiss() {
        hide(restoringActivation: false)
    }

    func present(from button: NSStatusBarButton) {
        anchor = button
        layout(animate: false)
        generation += 1
        panel.alphaValue = 0

        if previousApp == nil,
           let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = frontmost
        }

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()

        let currentGen = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == currentGen, self.isShown else { return }
            self.animateIn()
        }
        installEventMonitors()
    }

    func layout(animate: Bool) {
        guard let button = anchor, let window = button.window else { return }
        let anchorRect = window.convertToScreen(button.convert(button.bounds, to: nil))
        let frame = Self.frame(
            anchor: anchorRect,
            visible: window.screen?.visibleFrame,
            width: GlassPanelStyle.width,
            height: GlassPanelStyle.height
        )
        panel.setFrame(frame, display: true, animate: animate)
        panel.invalidateShadow()
    }

    nonisolated static func frame(
        anchor: NSRect,
        visible: NSRect?,
        width: CGFloat,
        height: CGFloat
    ) -> NSRect {
        var x = anchor.midX - width / 2
        if let visible {
            let margin = GlassPanelStyle.screenMargin
            x = min(max(x, visible.minX + margin), visible.maxX - width - margin)
        }
        let top = anchor.minY - GlassPanelStyle.menuBarGap
        return NSRect(x: x, y: top - height, width: width, height: height)
    }

    func tearDown() {
        previousApp = nil
        removeEventMonitors()
        panel.orderOut(nil)
        panel.contentViewController = nil
    }

    private func hide(restoringActivation: Bool = true) {
        removeEventMonitors()
        anchor = nil
        let currentGen = generation
        if restoringActivation {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == currentGen, !self.isShown else { return }
                let previous = self.previousApp
                self.previousApp = nil
                guard let previous,
                      !previous.isTerminated,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier
                        == ProcessInfo.processInfo.processIdentifier else {
                    return
                }
                NSApp.yieldActivation(to: previous)
                previous.activate(options: [])
            }
        } else {
            previousApp = nil
        }

        let finish = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == currentGen else { return }
                self.panel.orderOut(nil)
                self.panel.contentView?.layer?.opacity = 1
                self.onHidden?()
            }
        }

        guard panel.isVisible, let layer = panel.contentView?.layer else {
            finish()
            return
        }

        CATransaction.begin()
        CATransaction.setCompletionBlock(finish)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = GlassPanelStyle.closeDuration
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        layer.opacity = 0
        layer.add(fade, forKey: Self.closeAnimationKey)
        CATransaction.commit()
    }

    private func animateIn() {
        guard let layer = panel.contentView?.layer else {
            panel.alphaValue = 1
            return
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.panel.invalidateShadow() }
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.fromValue = GlassPanelStyle.openSlide
        slide.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [fade, slide]
        group.duration = GlassPanelStyle.openDuration
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.removeAnimation(forKey: Self.closeAnimationKey)
        layer.opacity = 1
        layer.add(group, forKey: "open")
        panel.alphaValue = 1
        CATransaction.commit()
    }

    private static let closeAnimationKey = "close"

    private func installEventMonitors() {
        guard eventMonitors.isEmpty else { return }
        if let global = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
            handler: { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isPinned, !Self.isScreenCaptureActive() else { return }
                    self.close()
                }
            }
        ) {
            eventMonitors.append(global)
        }

        if let localKey = NSEvent.addLocalMonitorForEvents(
            matching: .keyDown,
            handler: { [weak self] event in
                guard event.keyCode == 53 else { return event } // Esc
                MainActor.assumeIsolated { self?.close() }
                return nil
            }
        ) {
            eventMonitors.append(localKey)
        }

        if let localMouse = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
            handler: { [weak self] event in
                MainActor.assumeIsolated {
                    if let self, !self.isPinned, !Self.isScreenCaptureActive(),
                       let win = event.window, win !== self.panel,
                       win.level.rawValue < NSWindow.Level.statusBar.rawValue {
                        self.close(preservingActivation: true)
                    }
                }
                return event
            }
        ) {
            eventMonitors.append(localMouse)
        }
    }

    static func isScreenCaptureActive() -> Bool {
        let captureNames = [
            "screencaptureui", "screenshot", "snipaste", "pixpin",
            "cleanshot", "shottr", "ishot", "xsnip", "grab"
        ]
        if let front = NSWorkspace.shared.frontmostApplication {
            let bundleId = (front.bundleIdentifier ?? "").lowercased()
            let appName = (front.localizedName ?? "").lowercased()
            if captureNames.contains(where: { bundleId.contains($0) || appName.contains($0) }) {
                return true
            }
        }

        let selfPid = ProcessInfo.processInfo.processIdentifier
        let ignoredOwners: Set<String> = [
            "dock", "controlcenter", "control center", "notificationcenter",
            "notification center", "window server", "windowserver", "wallpaper"
        ]
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }

        let screenBounds = (NSScreen.main ?? NSScreen.screens.first)?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let minOverlayW = screenBounds.width * 0.70
        let minOverlayH = screenBounds.height * 0.70

        for win in infoList {
            let pid = (win[kCGWindowOwnerPID as String] as? Int32) ?? 0
            if pid == selfPid { continue }

            let owner = ((win[kCGWindowOwnerName as String] as? String) ?? "").lowercased()
            if ignoredOwners.contains(owner) { continue }
            if captureNames.contains(where: { owner.contains($0) }) {
                return true
            }

            let layer = (win[kCGWindowLayer as String] as? Int) ?? 0
            if layer >= 24,
               let boundsDict = win[kCGWindowBounds as String] as? NSDictionary,
               let rect = CGRect(dictionaryRepresentation: boundsDict),
               rect.width >= minOverlayW && rect.height >= minOverlayH {
                return true
            }
        }
        return false
    }

    private func removeEventMonitors() {
        for monitor in eventMonitors { NSEvent.removeMonitor(monitor) }
        eventMonitors.removeAll()
    }
}
