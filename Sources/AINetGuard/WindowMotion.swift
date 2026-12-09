import AppKit
import QuartzCore

@MainActor
enum WindowMotion {
    private static let animKey = "WindowMotionTransform"

    static func presentSpring(_ window: NSWindow, from anchorRect: NSRect? = nil) {
        if window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        window.alphaValue = 0
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)

        guard let contentView = window.contentView else {
            window.alphaValue = 1
            return
        }
        contentView.wantsLayer = true
        contentView.layoutSubtreeIfNeeded()

        guard let layer = contentView.layer else {
            window.alphaValue = 1
            return
        }

        layer.removeAnimation(forKey: animKey)
        layer.transform = CATransform3DIdentity

        let size = layer.bounds.size
        let cx = size.width * 0.5
        let cy = size.height * 0.5

        var startOffset = CGPoint.zero
        if let anchorRect {
            let winFrame = window.frame
            let dx = (anchorRect.midX - winFrame.midX) * 0.18
            let dy = (anchorRect.midY - winFrame.midY) * 0.18
            startOffset = CGPoint(
                x: min(max(dx, -64), 64),
                y: min(max(dy, -64), 64)
            )
        } else {
            startOffset = CGPoint(x: 0, y: 10)
        }

        let startTransform = centeredScaleAndTranslate(
            center: CGPoint(x: cx, y: cy),
            scale: 0.935,
            offset: startOffset
        )

        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: startTransform)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.stiffness = 340
        spring.damping = 27
        spring.mass = 0.9
        spring.initialVelocity = 0
        spring.duration = spring.settlingDuration
        spring.fillMode = .both
        spring.isRemovedOnCompletion = true

        layer.transform = CATransform3DIdentity
        layer.add(spring, forKey: animKey)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            window.animator().alphaValue = 1
        }
    }

    static func dismissSpring(_ window: NSWindow, completion: (() -> Void)? = nil) {
        guard window.isVisible else {
            window.orderOut(nil)
            completion?()
            return
        }

        guard let contentView = window.contentView else {
            window.orderOut(nil)
            completion?()
            return
        }
        contentView.wantsLayer = true
        guard let layer = contentView.layer else {
            window.orderOut(nil)
            completion?()
            return
        }

        let size = layer.bounds.size
        let endTransform = centeredScaleAndTranslate(
            center: CGPoint(x: size.width * 0.5, y: size.height * 0.5),
            scale: 0.96,
            offset: .zero
        )

        let scaleAnim = CABasicAnimation(keyPath: "transform")
        scaleAnim.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
        scaleAnim.toValue = NSValue(caTransform3D: endTransform)
        scaleAnim.duration = 0.15
        scaleAnim.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)
        scaleAnim.fillMode = .forwards
        scaleAnim.isRemovedOnCompletion = false
        layer.add(scaleAnim, forKey: animKey)

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)
            window.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                window.orderOut(nil)
                if let resetLayer = window.contentView?.layer {
                    resetLayer.removeAnimation(forKey: animKey)
                    resetLayer.transform = CATransform3DIdentity
                }
                window.alphaValue = 1
                completion?()
            }
        })
    }

    static func morphContentSize(_ window: NSWindow, to targetContentSize: NSSize, animate: Bool) {
        let currentSize = window.contentLayoutRect.size
        guard abs(currentSize.width - targetContentSize.width) > 1
            || abs(currentSize.height - targetContentSize.height) > 1 else {
            return
        }

        let currentFrame = window.frame
        let targetFrameSize = window.frameRect(
            forContentRect: NSRect(origin: .zero, size: targetContentSize)
        ).size

        var newOrigin = NSPoint(
            x: currentFrame.midX - targetFrameSize.width / 2,
            y: currentFrame.midY - targetFrameSize.height / 2
        )
        if let visible = (window.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            let margin: CGFloat = 12
            newOrigin.x = min(max(newOrigin.x, visible.minX + margin), visible.maxX - targetFrameSize.width - margin)
            newOrigin.y = min(max(newOrigin.y, visible.minY + margin), visible.maxY - targetFrameSize.height - margin)
        }
        let targetFrame = NSRect(origin: newOrigin, size: targetFrameSize)

        if animate && window.isVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.28
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                window.animator().setFrame(targetFrame, display: true)
            }
        } else {
            window.setFrame(targetFrame, display: true)
        }
    }

    private static func centeredScaleAndTranslate(
        center: CGPoint,
        scale: CGFloat,
        offset: CGPoint
    ) -> CATransform3D {
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, center.x + offset.x, center.y + offset.y, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -center.x, -center.y, 0)
        return t
    }
}
