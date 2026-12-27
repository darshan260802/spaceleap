import AppKit
import SwiftUI

/// One unbroken ring of colour flowing round the bar while Spaceleap listens, with waves on it that rise with the voice.
/// The waves are worked out once and macOS plays them by itself, so they stay smooth however busy the app is.
struct ListeningGlow: NSViewRepresentable {
    var isOn: Bool
    /// How loud it is, 0 to 1.
    var level: Float
    var radius: CGFloat

    func makeNSView(context: Context) -> GlowView { GlowView(radius: radius) }
    func updateNSView(_ view: GlowView, context: Context) {
        view.set(isOn)
        view.swell(isOn ? CGFloat(level) : 0)
    }

    final class GlowView: NSView {
        /// Starlight: the character's gold, through dusk colours, to the silver of the bar and back.
        private static let colours: [CGColor] = [
            (1.0, 0.80, 0.38), (1.0, 0.58, 0.55), (0.80, 0.58, 1.0), (0.45, 0.66, 1.0), (0.50, 0.90, 0.92), (0.96, 0.96, 1.0), (1.0, 0.80, 0.38),
        ].map { CGColor(srgbRed: $0.0, green: $0.1, blue: $0.2, alpha: 1) }

        private struct Wave {
            /// Points the crests stand out from the edge.
            var height: CGFloat
            /// Crests round the bar, how often they pass in one loop, and where they start. Whole numbers, so it has no seam.
            var parts: [(crests: Double, passes: Double, start: Double)]
            var loop: Double
            /// Seconds for the colours to go round once. Negative is the other way.
            var turn: Double
            /// Strength in silence and at full voice.
            var quiet: Float, loud: Float
        }

        private static let waves = [
            Wave(height: 11, parts: [(5, 2, 0), (8, -3, 0.35), (3, 1, 0.6)], loop: 7, turn: -9, quiet: 0, loud: 0.8),
            Wave(height: 5.5, parts: [(6, -2, 0.2), (9, 3, 0.7), (4, 1, 0.1)], loop: 6, turn: 6, quiet: 0.35, loud: 1),
        ]

        private struct Band { var holder = CALayer(), squash = CALayer(), light = CAGradientLayer(), shape = CAShapeLayer() }

        private let radius: CGFloat
        private let bands = GlowView.waves.map { _ in Band() }
        /// The steady line everything rises from.
        private let ring = Band()
        private var isOn = false
        private var level: CGFloat = 0
        private var drawn = CGSize.zero

        init(radius: CGFloat) {
            self.radius = radius
            super.init(frame: .zero)
            wantsLayer = true
            setAccessibilityElement(false)
            for band in bands + [ring] {
                band.light.type = .conic
                band.light.startPoint = CGPoint(x: 0.5, y: 0.5)
                band.light.endPoint = CGPoint(x: 0.5, y: 0)
                band.light.colors = Self.colours
                band.squash.addSublayer(band.light)
                band.holder.addSublayer(band.squash)
                band.holder.mask = band.shape
                band.holder.opacity = 0
                layer?.addSublayer(band.holder)
            }
            ring.shape.fillColor = nil
            ring.shape.strokeColor = .white
            ring.shape.lineWidth = 2
            bands.forEach { $0.shape.fillRule = .evenOdd }
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        /// Only for looking at. Clicks go to the bar.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        // MARK: Shape

        /// Even steps along the edge of the bar, each with the direction that points away from it.
        private func edge(_ count: Int) -> [(point: CGPoint, out: CGVector)] {
            let box = bounds.insetBy(dx: 1, dy: 1), r = min(radius - 1, box.height / 2), across = box.width - 2 * r, down = box.height - 2 * r, corner = .pi / 2 * r
            let sides: [(length: CGFloat, at: (CGFloat) -> (CGPoint, CGVector))] = [
                (across, { (CGPoint(x: box.minX + r + $0, y: box.maxY), CGVector(dx: 0, dy: 1)) }), (corner, Self.arc(CGPoint(x: box.maxX - r, y: box.maxY - r), r, .pi / 2)),
                (down, { (CGPoint(x: box.maxX, y: box.maxY - r - $0), CGVector(dx: 1, dy: 0)) }), (corner, Self.arc(CGPoint(x: box.maxX - r, y: box.minY + r), r, 0)),
                (across, { (CGPoint(x: box.maxX - r - $0, y: box.minY), CGVector(dx: 0, dy: -1)) }), (corner, Self.arc(CGPoint(x: box.minX + r, y: box.minY + r), r, -.pi / 2)),
                (down, { (CGPoint(x: box.minX, y: box.minY + r + $0), CGVector(dx: -1, dy: 0)) }), (corner, Self.arc(CGPoint(x: box.minX + r, y: box.maxY - r), r, .pi)),
            ]
            let whole = sides.reduce(0) { $0 + $1.length }
            return (0..<count).map { index in
                var place = whole * CGFloat(index) / CGFloat(count)
                for side in sides {
                    if place <= side.length { return side.at(place) }
                    place -= side.length
                }
                return sides[0].at(0)
            }
        }

        /// A quarter circle, clockwise from an angle.
        private static func arc(_ centre: CGPoint, _ r: CGFloat, _ from: CGFloat) -> (CGFloat) -> (CGPoint, CGVector) {
            { along in
                let angle = from - along / r, out = CGVector(dx: cos(angle), dy: sin(angle))
                return (CGPoint(x: centre.x + out.dx * r, y: centre.y + out.dy * r), out)
            }
        }

        /// The band between the edge and the crests at one moment of the loop.
        private static func path(_ wave: Wave, _ edge: [(point: CGPoint, out: CGVector)], _ moment: Double) -> CGPath {
            let path = CGMutablePath()
            func ring(_ lift: (Int) -> CGFloat) {
                path.addLines(between: edge.indices.map { CGPoint(x: edge[$0].point.x + edge[$0].out.dx * lift($0), y: edge[$0].point.y + edge[$0].out.dy * lift($0)) })
                path.closeSubpath()
            }
            ring { index in
                let place = Double(index) / Double(edge.count)
                let sum = wave.parts.reduce(0) { $0 + sin(2 * .pi * ($1.crests * place + $1.passes * moment + $1.start)) } / Double(wave.parts.count)
                // Rounded crests over a long calm, more like water than like a saw.
                return wave.height * CGFloat(pow(0.5 + 0.5 * sum, 1.7))
            }
            ring { _ in -1 }
            return path
        }

        override func layout() {
            super.layout()
            guard bounds.size != drawn, bounds.width > 2, bounds.height > 2 else { return }
            drawn = bounds.size
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for band in bands + [ring] {
                band.holder.frame = bounds
                band.shape.frame = band.holder.bounds
                band.squash.bounds = CGRect(origin: .zero, size: CGSize(width: bounds.width * 1.2, height: bounds.width * 1.2))
                band.squash.position = CGPoint(x: bounds.midX, y: bounds.midY)
                // Seen from the middle of a long bar, its short ends take up most of the circle. Squashing the wheel of colour evens that
                // out, so the colours run along every side at about the same pace.
                band.squash.transform = CATransform3DMakeScale(1, 0.49, 1)
                band.light.bounds = band.squash.bounds
                band.light.position = CGPoint(x: band.squash.bounds.midX, y: band.squash.bounds.midY)
            }
            ring.shape.path = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: min(radius - 1, bounds.height / 2 - 1), cornerHeight: min(radius - 1, bounds.height / 2 - 1), transform: nil)
            let edge = edge(132)
            for (band, wave) in zip(bands, Self.waves) { band.shape.path = Self.path(wave, edge, 0) }
            CATransaction.commit()
            if isOn { move() }
        }

        // MARK: Motion

        private func move() {
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, drawn.width > 2 else { return }
            let edge = edge(132)
            for (band, wave) in zip(bands, Self.waves) {
                let flow = CAKeyframeAnimation(keyPath: "path")
                flow.values = (0...36).map { Self.path(wave, edge, Double($0) / 36) }
                flow.duration = wave.loop
                flow.calculationMode = .linear
                flow.repeatCount = .infinity
                band.shape.add(flow, forKey: "flow")
                band.light.add(Self.turning(wave.turn), forKey: "turn")
            }
            ring.light.add(Self.turning(6), forKey: "turn")
        }

        private static func turning(_ seconds: Double) -> CABasicAnimation {
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            turn.toValue = seconds > 0 ? -2 * Double.pi : 2 * Double.pi
            turn.duration = abs(seconds)
            turn.repeatCount = .infinity
            return turn
        }

        private func rest() {
            for band in bands + [ring] {
                band.light.removeAnimation(forKey: "turn")
                band.shape.removeAnimation(forKey: "flow")
            }
        }

        /// The level comes 15 times a second, and macOS fills in between.
        func swell(_ new: CGFloat) {
            guard abs(new - level) > 0.02 || (new == 0 && level != 0) else { return }
            CATransaction.begin()
            // Quick to rise and slower to fall, like a sound dying away.
            CATransaction.setAnimationDuration(new > level ? 0.09 : 0.35)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            level = new
            if isOn { glow() }
            CATransaction.commit()
        }

        private func glow() {
            // Ordinary speech sits in the middle of the scale, and should already make waves.
            let voice = Float(min(1, pow(level, 0.7) * 1.15))
            for (band, wave) in zip(bands, Self.waves) { band.holder.opacity = wave.quiet + (wave.loud - wave.quiet) * voice }
            ring.holder.opacity = 1
        }

        func set(_ on: Bool) {
            guard on != isOn else { return }
            isOn = on
            if on { move() }
            CATransaction.begin()
            CATransaction.setAnimationDuration(on ? 0.4 : 0.3)
            // It moves only while it can be seen.
            CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { if let self, !self.isOn { self.rest() } } }
            if on { glow() } else { for band in bands + [ring] { band.holder.opacity = 0 } }
            CATransaction.commit()
        }
    }
}
