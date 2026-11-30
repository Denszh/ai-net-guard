import AppKit
import CoreGraphics

enum MenuBarIconRenderer {
    static let frameCount = 12

    private static let normalFrames: [NSImage] = (0..<frameCount).map { idx in
        bakeFrame(phase: Double(idx) / Double(frameCount), isAlert: false)
    }

    private static let alertFrames: [NSImage] = (0..<frameCount).map { idx in
        bakeFrame(phase: Double(idx) / Double(frameCount), isAlert: true)
    }

    static func image(frameIndex: Int, isAlert: Bool) -> NSImage {
        let idx = ((frameIndex % frameCount) + frameCount) % frameCount
        return isAlert ? alertFrames[idx] : normalFrames[idx]
    }

    private static func bakeFrame(phase: Double, isAlert: Bool) -> NSImage {
        let scale = 2
        let ptSize = 18
        let pxSize = ptSize * scale
        let cs = CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: nil,
            width: pxSize,
            height: pxSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return NSImage(size: NSSize(width: ptSize, height: ptSize))
        }

        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        ctx.setShouldAntialias(true)
        ctx.setAllowsAntialiasing(true)
        ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let cx: CGFloat = 8.0
        let cy: CGFloat = 9.5
        let r: CGFloat = 6.3

        // 1. Globe outer circle
        ctx.setLineWidth(1.25)
        ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))

        // 2. Clip inside globe for equator, latitude arcs, and rotating meridians
        ctx.saveGState()
        let globeClip = CGPath(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2), transform: nil)
        ctx.addPath(globeClip)
        ctx.clip()

        ctx.setLineWidth(0.95)
        ctx.move(to: CGPoint(x: cx - r, y: cy))
        ctx.addLine(to: CGPoint(x: cx + r, y: cy))
        ctx.strokePath()

        let latOffset = r * 0.48
        let latHalfW = sqrt(max(0, r * r - latOffset * latOffset))
        for sign: CGFloat in [-1.0, 1.0] {
            let y = cy + sign * latOffset
            ctx.move(to: CGPoint(x: cx - latHalfW, y: y))
            ctx.addQuadCurve(
                to: CGPoint(x: cx + latHalfW, y: y),
                control: CGPoint(x: cx, y: y + sign * 1.1)
            )
            ctx.strokePath()
        }

        let baseAngle = phase * .pi
        for mIdx in 0..<2 {
            let angle = baseAngle + Double(mIdx) * (.pi / 2.0)
            let rx = abs(CGFloat(cos(angle))) * r
            if rx < 0.7 {
                ctx.move(to: CGPoint(x: cx, y: cy - r))
                ctx.addLine(to: CGPoint(x: cx, y: cy + r))
                ctx.strokePath()
            } else {
                ctx.strokeEllipse(in: CGRect(x: cx - rx, y: cy - r, width: rx * 2, height: r * 2))
            }
        }
        ctx.restoreGState()

        // 3. Bottom-right mini protective shield badge
        let scx: CGFloat = 13.6
        let scy: CGFloat = 4.9

        func shieldPath(scale s: CGFloat) -> CGPath {
            let p = CGMutablePath()
            let w = 3.5 * s
            let top = scy + 3.8 * s
            let mid = scy + 2.4 * s
            let bot = scy - 3.9 * s
            p.move(to: CGPoint(x: scx, y: top))
            p.addLine(to: CGPoint(x: scx + w, y: mid))
            p.addCurve(
                to: CGPoint(x: scx, y: bot),
                control1: CGPoint(x: scx + w, y: scy - 0.6 * s),
                control2: CGPoint(x: scx + w * 0.45, y: scy - 2.6 * s)
            )
            p.addCurve(
                to: CGPoint(x: scx - w, y: mid),
                control1: CGPoint(x: scx - w * 0.45, y: scy - 2.6 * s),
                control2: CGPoint(x: scx - w, y: scy - 0.6 * s)
            )
            p.closeSubpath()
            return p
        }

        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.addPath(shieldPath(scale: 1.26))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.addPath(shieldPath(scale: 1.0))
        ctx.fillPath()

        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.setLineWidth(1.1)
        if isAlert {
            ctx.move(to: CGPoint(x: scx, y: scy + 1.9))
            ctx.addLine(to: CGPoint(x: scx, y: scy - 0.3))
            ctx.strokePath()
            ctx.fillEllipse(in: CGRect(x: scx - 0.6, y: scy - 2.0, width: 1.2, height: 1.2))
        } else {
            ctx.move(to: CGPoint(x: scx - 1.5, y: scy - 0.1))
            ctx.addLine(to: CGPoint(x: scx - 0.3, y: scy - 1.3))
            ctx.addLine(to: CGPoint(x: scx + 1.7, y: scy + 1.1))
            ctx.strokePath()
        }
        ctx.restoreGState()

        guard let cgImg = ctx.makeImage() else {
            return NSImage(size: NSSize(width: ptSize, height: ptSize))
        }
        let img = NSImage(cgImage: cgImg, size: NSSize(width: ptSize, height: ptSize))
        img.isTemplate = true
        return img
    }
}
