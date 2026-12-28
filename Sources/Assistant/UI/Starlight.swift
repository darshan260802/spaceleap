import SwiftUI

/// The bar's own edge, lit by the character while Spaceleap listens.
///
/// Every sound the user makes leaves the character as light and runs along the edge to the far end, and the stars it passes shine
/// brighter. In silence a faint light rests near the character. Nothing leaves the shape of the bar, and there is no colour but the
/// character's own.
struct Starlight: View {
    var isOn: Bool
    /// Nothing is being said, so fewer frames will do.
    var isCalm: Bool
    var radius: CGFloat
    var voice: VoiceTrace
    /// The loudness right now, 0 to 1. Asked for every frame, so nothing else has to be redrawn for it.
    var level: @MainActor () -> Float
    @Environment(\.accessibilityReduceMotion) private var isStill

    /// Room for the little light that spills over the edge.
    private static let margin: CGFloat = 8

    var body: some View {
        ZStack {
            if isOn {
                TimelineView(.animation(minimumInterval: isCalm ? 1 / 30 : 1 / 60)) { frame in
                    Canvas(opaque: false) { canvas, size in
                        MainActor.assumeIsolated { voice.hear(CGFloat(level()), at: frame.date.timeIntervalSinceReferenceDate) }
                        draw(&canvas, CGRect(origin: .zero, size: size).insetBy(dx: Self.margin, dy: Self.margin))
                    }
                }
                .transition(.opacity)
                .onAppear { voice.begin() }
                .onDisappear { voice.end() }
            }
        }
        .padding(-Self.margin)
        .animation(.easeOut(duration: 0.3), value: isOn)
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func draw(_ canvas: inout GraphicsContext, _ box: CGRect) {
        let edge = Path(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), cornerRadius: radius - 0.5, style: .continuous)
        func light(_ strength: (_ far: Double, _ voice: Double) -> Double) -> GraphicsContext.Shading {
            let count = 32
            let stops = (0...count).map { index -> Gradient.Stop in
                let far = Double(index) / Double(count), sound = isStill ? voice.now * (1 - 0.5 * far) : voice.earlier(far)
                return .init(color: Self.colour(far).opacity(strength(far, sound) * (isStill ? 1 : voice.reveal(far))), location: far)
            }
            return .linearGradient(Gradient(stops: stops), startPoint: CGPoint(x: box.minX, y: 0), endPoint: CGPoint(x: box.maxX, y: 0))
        }
        if voice.isHeard {
            // Falls inward, as light through a window does, and fades before it reaches the words.
            canvas.drawLayer { layer in
                layer.clip(to: edge)
                layer.addFilter(.blur(radius: 7))
                layer.stroke(edge, with: light { far, sound in 0.55 * sound * (1 - 0.35 * far) }, lineWidth: 7)
            }
            canvas.drawLayer { layer in
                layer.addFilter(.blur(radius: 2.5))
                layer.stroke(edge, with: light { _, sound in 0.4 * sound }, lineWidth: 1.5)
            }
        }
        let breath = isStill ? 0 : 0.05 * sin(voice.age * 1.3)
        canvas.stroke(edge, with: light { far, sound in
            let rest = (0.5 + breath) * pow(1 - far, 1.6)
            return rest + (0.95 - rest) * sound
        }, lineWidth: 1.25)
    }

    /// Orange beside the character, silver further out.
    private static func colour(_ far: Double) -> Color {
        let warmth = pow(max(0, 1 - far / 0.42), 1.3)
        return Color(red: 1, green: 1 - 0.52 * warmth, blue: 1 - 0.74 * warmth)
    }
}

/// The last moments of the voice, so a sound can be seen travelling. Used only while drawing, on the main thread.
final class VoiceTrace {
    /// One value for each sixtieth of a second.
    private var past = [CGFloat](repeating: 0, count: 64)
    private var next = 0
    private var smooth: CGFloat = 0
    /// Follows how loud this voice usually is on this microphone. A quiet one moves the light as much as a loud one.
    private var usual: CGFloat = 0.45
    private var last = 0.0
    private var spare = 0.0
    private(set) var age = 0.0

    var now: Double { smooth }
    var isHeard: Bool { smooth > 0.01 || past.contains { $0 > 0.01 } }

    func begin() {
        end()
        age = 0
    }

    func end() {
        past = past.map { _ in 0 }
        smooth = 0
        last = 0
    }

    func hear(_ level: CGFloat, at time: Double) {
        guard time > last else { return }
        let step = last == 0 ? 1 / 60 : min(0.1, time - last)
        last = time
        age += step
        // Room noise shouldn't make light.
        let sound = max(0, level - 0.1)
        usual = max(0.22, sound > usual ? usual + (sound - usual) * 0.3 : usual * pow(0.93, step))
        let wanted = min(1, sound / usual)
        // Quick to rise and slower to fall, like a sound dying away.
        smooth += (wanted - smooth) * (1 - exp(-step / (wanted > smooth ? 0.04 : 0.18)))
        spare += step * 60
        while spare >= 1 {
            past[next] = smooth
            next = (next + 1) % past.count
            spare -= 1
        }
    }

    /// The voice as it was a little while ago, for a place `far` (0 to 1) from the character. The far end is over half a second away.
    func earlier(_ far: Double) -> Double {
        let back = far * 36, whole = Int(back), part = back - Double(whole)
        func at(_ steps: Int) -> CGFloat { past[(next - 1 - steps + 2 * past.count) % past.count] }
        return (at(whole) * (1 - part) + at(whole + 1) * part) * (1 - 0.45 * far)
    }

    /// When listening starts the light spreads from the character.
    func reveal(_ far: Double) -> Double {
        let edge = age / 0.55 * 1.3 - far
        return min(1, max(0, edge / 0.3))
    }
}
