import AppKit
import SwiftUI

enum GlassPanelResizeEdge: Equatable {
    case none
    case left
    case right
    case bottom
    case bottomLeft
    case bottomRight

    @MainActor
    var cursor: NSCursor {
        if #available(macOS 15.0, *) {
            switch self {
            case .left:
                return .frameResize(position: .left, directions: .all)
            case .right:
                return .frameResize(position: .right, directions: .all)
            case .bottom:
                return .frameResize(position: .bottom, directions: .all)
            case .bottomLeft:
                return .frameResize(position: .bottomLeft, directions: .all)
            case .bottomRight:
                return .frameResize(position: .bottomRight, directions: .all)
            case .none:
                return .arrow
            }
        }
        switch self {
        case .left, .right:
            return .resizeLeftRight
        case .bottom, .bottomLeft, .bottomRight:
            return .resizeUpDown
        case .none:
            return .arrow
        }
    }

    nonisolated static func detect(at point: NSPoint, in bounds: NSRect) -> GlassPanelResizeEdge {
        guard bounds.width > 0, bounds.height > 0, bounds.contains(point) else { return .none }
        let edge = GlassPanelStyle.resizeEdgeMargin
        let corner = GlassPanelStyle.resizeCornerMargin

        if point.x <= corner && point.y <= corner { return .bottomLeft }
        if point.x >= bounds.width - corner && point.y <= corner { return .bottomRight }
        if point.x <= edge { return .left }
        if point.x >= bounds.width - edge { return .right }
        if point.y <= edge { return .bottom }
        return .none
    }

    nonisolated static func resizedFrame(
        from startFrame: NSRect,
        edge: GlassPanelResizeEdge,
        delta: NSPoint,
        visibleFrame: NSRect?
    ) -> NSRect {
        guard edge != .none else { return startFrame }

        var desiredWidth = startFrame.width
        var desiredHeight = startFrame.height

        switch edge {
        case .left:
            desiredWidth = startFrame.width - delta.x
        case .right:
            desiredWidth = startFrame.width + delta.x
        case .bottom:
            desiredHeight = startFrame.height - delta.y
        case .bottomLeft:
            desiredWidth = startFrame.width - delta.x
            desiredHeight = startFrame.height - delta.y
        case .bottomRight:
            desiredWidth = startFrame.width + delta.x
            desiredHeight = startFrame.height - delta.y
        case .none:
            break
        }

        let clamped = GlassPanelStyle.clampedSize(
            NSSize(width: desiredWidth, height: desiredHeight),
            visibleFrame: visibleFrame
        )
        var finalWidth = clamped.width
        var finalHeight = clamped.height

        if let visible = visibleFrame {
            let margin = GlassPanelStyle.screenMargin
            switch edge {
            case .left, .bottomLeft:
                let maxW = max(GlassPanelStyle.minWidth, min(GlassPanelStyle.maxWidth, startFrame.maxX - (visible.minX + margin)))
                finalWidth = min(finalWidth, maxW).rounded()
            case .right, .bottomRight:
                let maxW = max(GlassPanelStyle.minWidth, min(GlassPanelStyle.maxWidth, (visible.maxX - margin) - startFrame.minX))
                finalWidth = min(finalWidth, maxW).rounded()
            case .bottom, .none:
                break
            }

            if edge == .bottom || edge == .bottomLeft || edge == .bottomRight {
                let maxH = max(GlassPanelStyle.minHeight, min(GlassPanelStyle.maxHeight, startFrame.maxY - (visible.minY + margin)))
                finalHeight = min(finalHeight, maxH).rounded()
            }
        }

        let newX: CGFloat
        switch edge {
        case .left, .bottomLeft:
            newX = startFrame.maxX - finalWidth
        default:
            newX = startFrame.minX
        }
        let newY = startFrame.maxY - finalHeight

        return NSRect(x: newX, y: newY, width: finalWidth, height: finalHeight)
    }
}

final class GlassPanelResizeOverlayView: NSView {
    var onResizeBegan: (() -> Void)?
    var onResizeEnded: ((NSSize) -> Void)?
    var onResetSize: (() -> Void)?

    private var isShowingResizeCursor = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return GlassPanelResizeEdge.detect(at: local, in: bounds) != .none ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        let options: NSTrackingArea.Options = [
            .mouseEnteredAndExited,
            .mouseMoved,
            .cursorUpdate,
            .activeAlways,
            .inVisibleRect
        ]
        addTrackingArea(NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil))
    }

    private func updateCursor(for windowPoint: NSPoint) {
        let local = convert(windowPoint, from: nil)
        let edge = GlassPanelResizeEdge.detect(at: local, in: bounds)
        if edge != .none {
            edge.cursor.set()
            isShowingResizeCursor = true
        } else if isShowingResizeCursor {
            NSCursor.arrow.set()
            isShowingResizeCursor = false
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        updateCursor(for: event.locationInWindow)
    }

    override func mouseMoved(with event: NSEvent) {
        updateCursor(for: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        if isShowingResizeCursor {
            NSCursor.arrow.set()
            isShowingResizeCursor = false
        }
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let edge = GlassPanelResizeEdge.detect(at: local, in: bounds)
        guard edge != .none, let window else {
            super.mouseDown(with: event)
            return
        }

        if event.clickCount == 2 {
            onResetSize?()
            return
        }

        onResizeBegan?()
        let startFrame = window.frame
        let startMouse = NSEvent.mouseLocation
        let visibleFrame = window.screen?.visibleFrame
        edge.cursor.set()
        isShowingResizeCursor = true

        window.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            timeout: NSEvent.foreverDuration,
            mode: .eventTracking
        ) { [weak self, weak window] trackedEvent, stop in
            guard let self, let window, let trackedEvent else {
                stop.pointee = true
                return
            }

            if trackedEvent.type == .leftMouseUp {
                stop.pointee = true
                let endPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
                self.updateCursor(for: endPoint)
                self.onResizeEnded?(window.frame.size)
                return
            }

            let currentMouse = NSEvent.mouseLocation
            let delta = NSPoint(x: currentMouse.x - startMouse.x, y: currentMouse.y - startMouse.y)
            let newFrame = GlassPanelResizeEdge.resizedFrame(
                from: startFrame,
                edge: edge,
                delta: delta,
                visibleFrame: visibleFrame
            )
            window.setFrame(newFrame, display: true)
            window.invalidateShadow()
            edge.cursor.set()
        }
    }
}

final class GlassPanelContainerViewController: NSViewController {
    private let childContentVC: NSViewController
    let resizeOverlay = GlassPanelResizeOverlayView()

    init(contentViewController: NSViewController) {
        self.childContentVC = contentViewController
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: GlassPanelStyle.width, height: GlassPanelStyle.height))
        container.wantsLayer = true
        if let layer = container.layer {
            layer.cornerRadius = GlassPanelStyle.cornerRadius
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
        }

        addChild(childContentVC)
        childContentVC.view.frame = container.bounds
        childContentVC.view.autoresizingMask = [.width, .height]
        container.addSubview(childContentVC.view)

        resizeOverlay.frame = container.bounds
        resizeOverlay.autoresizingMask = [.width, .height]
        container.addSubview(resizeOverlay, positioned: .above, relativeTo: childContentVC.view)

        self.view = container
    }
}

final class GlassPanel: NSPanel {
    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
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
        minSize = NSSize(width: GlassPanelStyle.minWidth, height: GlassPanelStyle.minHeight)
        maxSize = NSSize(width: GlassPanelStyle.maxWidth, height: GlassPanelStyle.maxHeight)
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }

    var onPerformClose: ((Bool) -> Void)?
    override func performClose(_ sender: Any?) { onPerformClose?(false) }

    func closeForWindowHandoff() { onPerformClose?(true) }
}

/// Borderless transparent floating panel carrying a single behind-window glass surface,
/// driven by `NSStatusItem.expandedInterfaceDelegate` on macOS 27+ (matching Syrtis).
@MainActor
final class GlassPanelPresenter: NSObject, NSWindowDelegate {
    private static let savedWidthKey = "AINetGuard.GlassPanelWidth"
    private static let savedHeightKey = "AINetGuard.GlassPanelHeight"

    private let panel = GlassPanel()
    private let containerVC: GlassPanelContainerViewController
    private weak var anchor: NSStatusBarButton?
    private var cancelSession: (() -> Void)?
    private weak var sessionOwner: AnyObject?
    private var eventMonitors: [Any] = []
    private var generation = 0
    private var isResizing = false
    private var panelSize: NSSize
    var previousApp: NSRunningApplication?
    var onHidden: (() -> Void)?
    var onVisibilityChanged: ((Bool) -> Void)?
    var isPinned: Bool = false {
        didSet {
            panel.level = isPinned ? .floating : .popUpMenu
        }
    }

    var isShown: Bool { anchor != nil }
    var hasSession: Bool { cancelSession != nil }
    var currentFrame: NSRect? { panel.isVisible ? panel.frame : nil }

    init(contentViewController: NSViewController) {
        self.containerVC = GlassPanelContainerViewController(contentViewController: contentViewController)
        self.panelSize = Self.loadSavedSize()
        super.init()

        panel.delegate = self
        panel.contentViewController = containerVC
        panel.onPerformClose = { [weak self] preservingActivation in
            self?.close(preservingActivation: preservingActivation)
        }

        containerVC.resizeOverlay.onResizeBegan = { [weak self] in
            self?.isResizing = true
        }
        containerVC.resizeOverlay.onResizeEnded = { [weak self] size in
            guard let self else { return }
            self.isResizing = false
            self.persistSize(size)
        }
        containerVC.resizeOverlay.onResetSize = { [weak self] in
            guard let self else { return }
            self.resetToDefaultSize()
        }
    }

    private static func loadSavedSize() -> NSSize {
        let defaults = UserDefaults.standard
        let w = defaults.object(forKey: savedWidthKey) as? Double
        let h = defaults.object(forKey: savedHeightKey) as? Double
        return GlassPanelStyle.clampedSize(NSSize(
            width: w ?? Double(GlassPanelStyle.width),
            height: h ?? Double(GlassPanelStyle.height)
        ))
    }

    private func persistSize(_ rawSize: NSSize) {
        let clamped = GlassPanelStyle.clampedSize(rawSize, visibleFrame: panel.screen?.visibleFrame)
        panelSize = clamped
        UserDefaults.standard.set(Double(clamped.width), forKey: Self.savedWidthKey)
        UserDefaults.standard.set(Double(clamped.height), forKey: Self.savedHeightKey)
    }

    private func resetToDefaultSize() {
        panelSize = NSSize(width: GlassPanelStyle.width, height: GlassPanelStyle.height)
        UserDefaults.standard.removeObject(forKey: Self.savedWidthKey)
        UserDefaults.standard.removeObject(forKey: Self.savedHeightKey)
        layout(animate: true)
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        isResizing = true
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        GlassPanelStyle.clampedSize(frameSize, visibleFrame: sender.screen?.visibleFrame)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        isResizing = false
        persistSize(panel.frame.size)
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
        let cancel = cancelSession
        sessionOwner = nil
        cancelSession = nil
        cancel?()
        hide(restoringActivation: !preservingActivation)
    }

    func sessionDidEnd(for owner: AnyObject) {
        guard owner === sessionOwner else { return }
        sessionOwner = nil
        cancelSession = nil
        if !isPinned && !isResizing && !Self.isScreenCaptureActive() {
            hide(restoringActivation: true)
        }
    }

    func dismiss() {
        hide(restoringActivation: false)
    }

    func present(from button: NSStatusBarButton) {
        anchor = button
        onVisibilityChanged?(true)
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
        let clamped = GlassPanelStyle.clampedSize(panelSize, visibleFrame: window.screen?.visibleFrame)
        let frame = Self.frame(
            anchor: anchorRect,
            visible: window.screen?.visibleFrame,
            width: clamped.width,
            height: clamped.height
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
        let clamped = GlassPanelStyle.clampedSize(NSSize(width: width, height: height), visibleFrame: visible)
        var x = anchor.midX - clamped.width / 2
        let top = anchor.minY - GlassPanelStyle.menuBarGap
        var finalHeight = clamped.height
        if let visible {
            let margin = GlassPanelStyle.screenMargin
            x = min(max(x, visible.minX + margin), visible.maxX - clamped.width - margin)
            let maxAvailH = top - (visible.minY + margin)
            if maxAvailH >= GlassPanelStyle.minHeight {
                finalHeight = min(finalHeight, maxAvailH).rounded()
            }
        }
        return NSRect(x: x, y: top - finalHeight, width: clamped.width, height: finalHeight)
    }

    func tearDown() {
        previousApp = nil
        removeEventMonitors()
        onVisibilityChanged?(false)
        panel.orderOut(nil)
        panel.contentViewController = nil
    }

    private func hide(restoringActivation: Bool = true) {
        isResizing = false
        removeEventMonitors()
        anchor = nil
        onVisibilityChanged?(false)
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
                if let l = self.panel.contentView?.layer {
                    l.removeAnimation(forKey: Self.closeAnimationKey)
                    l.removeAnimation(forKey: "open")
                    l.transform = CATransform3DIdentity
                    l.opacity = 1
                }
                self.onHidden?()
            }
        }

        guard panel.isVisible, let layer = panel.contentView?.layer else {
            finish()
            return
        }

        let topCenter = CGPoint(x: layer.bounds.width * 0.5, y: layer.bounds.height)
        var endTransform = CATransform3DIdentity
        endTransform = CATransform3DTranslate(endTransform, topCenter.x, topCenter.y + 5, 0)
        endTransform = CATransform3DScale(endTransform, 0.97, 0.97, 1)
        endTransform = CATransform3DTranslate(endTransform, -topCenter.x, -topCenter.y, 0)

        CATransaction.begin()
        CATransaction.setCompletionBlock(finish)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let scale = CABasicAnimation(keyPath: "transform")
        scale.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
        scale.toValue = NSValue(caTransform3D: endTransform)
        let group = CAAnimationGroup()
        group.animations = [fade, scale]
        group.duration = 0.14
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)
        layer.removeAnimation(forKey: "open")
        layer.opacity = 0
        layer.transform = endTransform
        layer.add(group, forKey: Self.closeAnimationKey)
        CATransaction.commit()
    }

    private func animateIn() {
        guard let layer = panel.contentView?.layer else {
            panel.alphaValue = 1
            return
        }

        let topCenter = CGPoint(x: layer.bounds.width * 0.5, y: layer.bounds.height)
        var startTransform = CATransform3DIdentity
        startTransform = CATransform3DTranslate(startTransform, topCenter.x, topCenter.y + GlassPanelStyle.openSlide, 0)
        startTransform = CATransform3DScale(startTransform, 0.955, 0.955, 1)
        startTransform = CATransform3DTranslate(startTransform, -topCenter.x, -topCenter.y, 0)

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.panel.invalidateShadow() }
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.18
        fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)

        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: startTransform)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.stiffness = 400
        spring.damping = 29
        spring.mass = 0.85
        spring.duration = spring.settlingDuration

        layer.removeAnimation(forKey: Self.closeAnimationKey)
        layer.transform = CATransform3DIdentity
        layer.opacity = 1
        layer.add(fade, forKey: "openFade")
        layer.add(spring, forKey: "open")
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
                    guard let self,
                          !self.isPinned,
                          !self.isResizing,
                          !self.panel.frame.insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation),
                          !Self.isScreenCaptureActive() else { return }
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
                    if let self, !self.isPinned, !self.isResizing, !Self.isScreenCaptureActive(),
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
            "cleanshot", "shottr", "ishot", "xsnip", "grab",
            "snagit", "monosnap", "lightshot", "skitch"
        ]
        if let front = NSWorkspace.shared.frontmostApplication {
            let bundleId = (front.bundleIdentifier ?? "").lowercased()
            let appName = (front.localizedName ?? "").lowercased()
            if captureNames.contains(where: { bundleId.contains($0) || appName.contains($0) }) {
                return true
            }
        }

        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }

        let selfPid = ProcessInfo.processInfo.processIdentifier
        let screenBounds = (NSScreen.main ?? NSScreen.screens.first)?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return isScreenCaptureWindowList(infoList, selfPid: selfPid, screenBounds: screenBounds)
    }

    static func isScreenCaptureWindowList(
        _ infoList: [[String: Any]],
        selfPid: Int32,
        screenBounds: CGRect
    ) -> Bool {
        let ignoredOwners: Set<String> = [
            "dock", "controlcenter", "control center", "notificationcenter",
            "notification center", "window server", "windowserver", "wallpaper",
            "loginwindow", "systemuiserver", "spotlight"
        ]
        let ignoredOwnerKeywords = [
            "betterdisplay", "betterdummy", "f.lux", "flux",
            "monitorcontrol", "lunar", "vivid", "hazeover",
            "shady", "nighttone", "brightness slider", "displaylink",
            "bartender", "jordanbaird-ice"
        ]
        let ignoredWindowNameKeywords = [
            "compositor filter overlay", "display overlay",
            "color filter", "screen dimmer", "gamma overlay"
        ]
        let knownCaptureOwners = [
            "screencaptureui", "screenshot", "snipaste", "pixpin",
            "cleanshot", "shottr", "ishot", "xsnip", "grab",
            "snagit", "monosnap", "lightshot", "skitch",
            "wechat", "weixin", "wxwork", "feishu", "lark", "dingtalk", "qq"
        ]

        let minOverlayW = screenBounds.width * 0.70
        let minOverlayH = screenBounds.height * 0.70

        for win in infoList {
            let pid = (win[kCGWindowOwnerPID as String] as? Int32) ?? 0
            if pid == selfPid { continue }

            if let alpha = win[kCGWindowAlpha as String] as? Double, alpha <= 0.001 {
                continue
            }

            let owner = ((win[kCGWindowOwnerName as String] as? String) ?? "").lowercased()
            if ignoredOwners.contains(owner) { continue }
            if ignoredOwnerKeywords.contains(where: { owner.contains($0) }) { continue }

            let winName = ((win[kCGWindowName as String] as? String) ?? "").lowercased()
            if !winName.isEmpty && ignoredWindowNameKeywords.contains(where: { winName.contains($0) }) {
                continue
            }

            let layer = (win[kCGWindowLayer as String] as? Int) ?? 0
            guard layer >= 24,
                  let boundsDict = win[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.width >= minOverlayW && rect.height >= minOverlayH else {
                continue
            }

            let isKnownCaptureOwner = knownCaptureOwners.contains(where: { owner.contains($0) })
            if isKnownCaptureOwner || layer < 1_000_000 {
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
