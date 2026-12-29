import SwiftUI

struct WaylineLogo: NSViewRepresentable {
    let connected: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> Mark { Mark() }
    func updateNSView(_ view: Mark, context: Context) {
        view.setAnimated(connected && !reduceMotion)
    }

    final class Mark: NSView {
        private let icon = CALayer()
        private let badge = CALayer()
        private let arrows = [CAShapeLayer(), CAShapeLayer()]

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            let art = Bundle.main.url(forResource: "ProxyMark", withExtension: "png")!
            icon.contents = NSImage(contentsOf: art)!.cgImage(forProposedRect: nil, context: nil, hints: nil)
            icon.minificationFilter = .trilinear
            layer?.addSublayer(icon)

            // Match make-icon.swift's 1024-point artwork. Cover only the arrow glyphs,
            // leaving the original tile, ribbon, badge rim and static icon untouched.
            badge.bounds = CGRect(x: 0, y: 0, width: 224, height: 224)
            badge.cornerRadius = 112
            badge.backgroundColor = NSColor(srgbRed: 0.075, green: 0.15, blue: 0.35, alpha: 1).cgColor
            badge.isHidden = true
            icon.addSublayer(badge)
            for (index, arrow) in arrows.enumerated() {
                let left = index == 0
                let tip: CGFloat = left ? 57 : 167
                let y: CGFloat = left ? 149 : 75
                let elbow = tip + (left ? 33 : -33)
                let path = CGMutablePath()
                path.move(to: CGPoint(x: 224-tip, y: y))
                path.addLine(to: CGPoint(x: tip, y: y))
                path.move(to: CGPoint(x: elbow, y: y+33))
                path.addLine(to: CGPoint(x: tip, y: y))
                path.addLine(to: CGPoint(x: elbow, y: y-33))
                arrow.frame = badge.bounds
                arrow.path = path
                arrow.strokeColor = NSColor.white.cgColor
                arrow.fillColor = nil
                arrow.lineWidth = 18
                arrow.lineJoin = .round
                arrow.lineCap = .round
                badge.addSublayer(arrow)
            }
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            let scale = bounds.width / 1024
            icon.frame = bounds
            badge.position = CGPoint(x: 782 * scale, y: 247 * scale)
            badge.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        }

        func setAnimated(_ enabled: Bool) {
            guard enabled == badge.isHidden else { return }
            badge.isHidden = !enabled
            for (index, arrow) in arrows.enumerated() {
                guard enabled else { arrow.removeAllAnimations(); continue }
                let travel = index == 0 ? -36 : 36
                let move = CAKeyframeAnimation(keyPath: "transform.translation.x")
                move.values = [0, travel, -travel, 0, 0]
                move.keyTimes = [0, 0.28, 0.29, 0.6, 1]
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [1, 1, 0, 0, 1, 1]
                fade.keyTimes = [0, 0.12, 0.27, 0.30, 0.52, 1]
                let cycle = CAAnimationGroup()
                cycle.duration = 2.4
                move.duration = cycle.duration
                fade.duration = cycle.duration
                cycle.animations = [move, fade]
                cycle.timeOffset = Double(index) * 1.2
                cycle.repeatCount = .infinity
                cycle.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
                arrow.add(cycle, forKey: "transfer")
            }
        }
    }
}
