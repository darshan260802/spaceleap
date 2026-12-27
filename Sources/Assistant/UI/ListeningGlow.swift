import SwiftUI

/// The edge of the bar while Spaceleap listens: a thin line, from which a voice raises hills of colour.
///
/// Every syllable starts at the character and runs along both sides to the far end, so what is seen is what is being said. In
/// silence only the line is left.
struct ListeningGlow: View {
    var isOn: Bool
    var radius: CGFloat
    /// The loudness right now, 0 to 1. Asked for every frame, so nothing else has to be redrawn for it.
    var level: @MainActor () -> Float

    /// Room round the bar for the hills.
    private static let margin: CGFloat = 14

    var body: some View {
        ZStack { if isOn { Ring(radius: radius, margin: Self.margin, level: level).transition(.opacity) } }
            .padding(-Self.margin)
            .animation(.easeInOut(duration: 0.35), value: isOn)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct Ring: View {
    var radius: CGFloat
    var margin: CGFloat
    var level: @MainActor () -> Float
    @LocalState private var voice = VoiceTrace()
    @Environment(\.accessibilityReduceMotion) private var isStill

    /// The colours lie over each other, the widest hills at the back. `crests` and `drift` differ, so the skyline never repeats.
    private static let hills: [(colour: Color, reach: Double, crests: (Double, Double), drift: (Double, Double), start: Double)] = [
        (Color(red: 0.36, green: 0.36, blue: 1.00), 13, (8, 13), (0.9, -1.5), 0.0),
        (Color(red: 0.90, green: 0.16, blue: 0.95), 12.5, (10, 17), (-1.3, 1.9), 1.7),
        (Color(red: 1.00, green: 0.30, blue: 0.42), 10, (11, 19), (1.6, -2.2), 3.1),
        (Color(red: 1.00, green: 0.72, blue: 0.12), 8, (13, 22), (-1.9, 2.6), 4.4),
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60)) { frame in
            Canvas(opaque: false) { canvas, size in
                let now = voice.time(frame.date.timeIntervalSinceReferenceDate)
                voice.hear(MainActor.assumeIsolated { CGFloat(level()) }, at: now)
                draw(&canvas, size, isStill ? 0 : now)
            }
        }
    }

    private func draw(_ canvas: inout GraphicsContext, _ size: CGSize, _ now: Double) {
        let box = CGRect(origin: .zero, size: size).insetBy(dx: margin + 0.75, dy: margin + 0.75), edge = Edge(box, radius: min(radius - 0.75, box.height / 2))
        let line = Path(roundedRect: box, cornerRadius: edge.radius, style: .circular)
        if voice.now > 0.01 || voice.earlier(1) > 0.01 {
            canvas.drawLayer { layer in
                // Full strength at the line, fading outward, so the tops are soft and nothing has a hard rim.
                layer.clipToLayer { fade in
                    fade.addFilter(.blur(radius: 4.5))
                    fade.stroke(line, with: .color(.white), lineWidth: 15)
                }
                for hill in Self.hills {
                    let hills = edge.band { place, far in
                        let turn = 2 * Double.pi * place
                        let shape = 0.6 * sin(hill.crests.0 * turn + hill.drift.0 * now + hill.start) + 0.4 * sin(hill.crests.1 * turn + hill.drift.1 * now + hill.start * 2)
                        // Only the upper part stands out, which leaves separate slim hills with long, flat feet.
                        let hump = max(0, shape + 0.3) / 1.3
                        return hill.reach * voice.earlier(far) * hump * hump
                    }
                    // Where two lie over each other they add up to a brighter colour, as light does.
                    layer.blendMode = .screen
                    layer.fill(hills, with: .color(hill.colour), style: .init(eoFill: true))
                }
            }
        }
        canvas.stroke(line, with: .color(.white.opacity(0.62 + 0.33 * voice.now)), lineWidth: 1.5)
    }
}

/// The last moments of the voice, so a sound can be seen travelling.
@MainActor private final class VoiceTrace {
    private var past = [CGFloat](repeating: 0, count: 64)
    private var next = 0
    private var smooth: CGFloat = 0
    /// Follows how loud this voice usually is on this microphone. A quiet one moves the light as much as a loud one.
    private var usual: CGFloat = 0.45
    private var last = 0.0
    private var began: Double?

    var now: CGFloat { smooth }

    func time(_ date: Double) -> Double {
        if began == nil { began = date }
        return date - began! + 1
    }

    func hear(_ level: CGFloat, at time: Double) {
        guard time > last else { return }
        let step = min(0.1, last == 0 ? 1 / 60 : time - last)
        last = time
        // Room noise shouldn't make waves.
        let sound = max(0, level - 0.1)
        usual = max(0.22, sound > usual ? usual + (sound - usual) * 0.3 : usual * pow(0.93, step))
        let wanted = min(1, sound / usual)
        // Quick to rise and slower to fall, like a sound dying away.
        smooth += (wanted - smooth) * (1 - exp(-step / (wanted > smooth ? 0.035 : 0.16)))
        past[next] = smooth
        next = (next + 1) % past.count
    }

    /// The voice as it was a little while ago, for a place `far` (0 to 1) from the character.
    func earlier(_ far: Double) -> CGFloat {
        let back = far * 30, whole = Int(back), part = back - Double(whole)
        func at(_ frames: Int) -> CGFloat { past[(next - 1 - frames + 2 * past.count) % past.count] }
        // It loses a little strength on the way.
        return (at(whole) * (1 - part) + at(whole + 1) * part) * (1 - 0.3 * far)
    }
}

/// The outline of the bar, walked in even steps.
private struct Edge {
    let radius: CGFloat
    private let points: [(point: CGPoint, out: CGVector, place: Double, far: Double)]

    init(_ box: CGRect, radius r: CGFloat) {
        radius = r
        let across = box.width - 2 * r, down = max(0, box.height - 2 * r), corner = .pi / 2 * r, whole = 2 * (across + down) + 4 * corner, count = 300
        func arc(_ x: CGFloat, _ y: CGFloat, _ from: CGFloat, _ along: CGFloat) -> (CGPoint, CGVector) {
            let angle = from + along / r, out = CGVector(dx: cos(angle), dy: sin(angle))
            return (CGPoint(x: x + out.dx * r, y: y + out.dy * r), out)
        }
        func at(_ distance: CGFloat) -> (CGPoint, CGVector) {
            var d = distance
            if d < across { return (CGPoint(x: box.minX + r + d, y: box.minY), CGVector(dx: 0, dy: -1)) }; d -= across
            if d < corner { return arc(box.maxX - r, box.minY + r, -.pi / 2, d) }; d -= corner
            if d < down { return (CGPoint(x: box.maxX, y: box.minY + r + d), CGVector(dx: 1, dy: 0)) }; d -= down
            if d < corner { return arc(box.maxX - r, box.maxY - r, 0, d) }; d -= corner
            if d < across { return (CGPoint(x: box.maxX - r - d, y: box.maxY), CGVector(dx: 0, dy: 1)) }; d -= across
            if d < corner { return arc(box.minX + r, box.maxY - r, .pi / 2, d) }; d -= corner
            if d < down { return (CGPoint(x: box.minX, y: box.maxY - r - d), CGVector(dx: -1, dy: 0)) }; d -= down
            return arc(box.minX + r, box.minY + r, .pi, min(d, corner))
        }
        points = (0..<count).map { index in
            let place = Double(index) / Double(count), (point, out) = at(whole * place)
            return (point, out, place, Double((point.x - box.minX) / box.width))
        }
    }

    /// The area between the edge and a skyline that stands `lift` points out from it.
    func band(_ lift: (_ place: Double, _ far: Double) -> Double) -> Path {
        var area = path(lift)
        area.addPath(path { _, _ in 0 })
        return area
    }

    /// A smooth closed line that stands `lift` points out from the edge.
    func path(_ lift: (_ place: Double, _ far: Double) -> Double) -> Path {
        let moved = points.map { spot -> CGPoint in
            let by = lift(spot.place, spot.far)
            return CGPoint(x: spot.point.x + spot.out.dx * by, y: spot.point.y + spot.out.dy * by)
        }
        func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        return Path { path in
            path.move(to: middle(moved[moved.count - 1], moved[0]))
            // Curves through the midpoints have no corners.
            for index in moved.indices { path.addQuadCurve(to: middle(moved[index], moved[(index + 1) % moved.count]), control: moved[index]) }
            path.closeSubpath()
        }
    }
}
