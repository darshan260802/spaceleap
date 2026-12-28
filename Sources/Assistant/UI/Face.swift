import SwiftUI

/// What the face is showing.
enum Mood: Equatable {
    case idle, listening, typing, thinking, working, paused, asking, happy, sad
}

/// What goes on around the character. Asked for every frame, so it can follow things without anything else being redrawn.
struct Surroundings {
    /// Where it has reason to look, from the middle of its face: 1 is far to the right or down, -1 far to the left or up.
    var target: CGVector?
    /// It reads a reply aloud.
    var isTalking = false
    /// The pointer is on it.
    var isTouched = false
    /// Somebody who isn't the user is speaking.
    var hearsOther = false
    /// It draws on a canvas.
    var isDrawing = false
    /// It does everything without asking.
    var isTrusted = false
}

/// The app's character: a small glowing world with a moon in orbit. The eyes say what it is paying attention to and
/// the moon says how busy it is. How it moves is in FaceAnimator.
struct Face: View {
    var mood: Mood = .idle
    /// Loudness of the user's voice, 0 to 1.
    var level: Float = 0
    var size: CGFloat = 40
    /// A hidden window would otherwise go on drawing and use the battery for nothing.
    var isPaused = false
    /// Changing this makes it leap once.
    var leaps = 0
    /// Changing this pokes it.
    var pokes = 0
    var around: @MainActor () -> Surroundings = { Surroundings() }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @LocalFaceState private var animator = FaceAnimator()

    var body: some View {
        TimelineView(.animation(minimumInterval: isCalm ? 1 / 30 : 1 / 60, paused: isPaused)) { context in
            Canvas { canvas, area in
                let look = MainActor.assumeIsolated { animator.step(to: mood, level: Double(level), around: around(), at: context.date.timeIntervalSinceReferenceDate, still: reduceMotion) }
                FaceArtist.draw(look, in: &canvas, size: min(area.width, area.height))
            }
        }
        .frame(width: size, height: size)
        .onChange(of: leaps) { animator.play(.leap) }
        .onChange(of: pokes) { animator.poke() }
        // It leaps in when it appears.
        .onChange(of: isPaused) { _, paused in if !paused { animator.play(.leap) } }
        .accessibilityHidden(true)
    }

    private var isCalm: Bool { [.idle, .paused, .typing].contains(mood) || (mood == .listening && level < 0.05) }
}

/// `@State` needs a compiler plugin that ships only with Xcode. This names the same property wrapper directly.
typealias LocalFaceState = SwiftUI.State

/// Everything the drawing depends on. Each value eases toward its target, so any mood can turn into any other.
struct FacePose {
    var eyeOpen = 1.0, eyeSize = 1.0
    /// 1 is a happy arch, -1 a worried one.
    var eyeArch = 0.0
    var lookX = 0.0, lookY = 0.0
    /// Degrees.
    var tilt = 0.0
    var drop = 0.0, scale = 1.0
    /// Taller than wide above 1, squashed below it.
    var stretch = 1.0
    /// Turns per second.
    var moonSpeed = 0.08
    var moonReach = 1.0
    var smile = 0.0, glow = 0.3
    /// How much larger one eye is than the other, for a curious look.
    var curious = 0.0
    /// 1 closes the eyes softly, as in sleep.
    var rest = 0.0
    /// 0 to 1, for speech and surprise.
    var mouthOpen = 0.0
    /// The tip of the tongue, out while it concentrates.
    var tongue = 0.0
    var blush = 0.0
    /// 1 turns the moon gold: it does everything without asking.
    var goldMoon = 0.0
    var moonAngle = 0.6
    /// How far the world itself has turned.
    var spin = 0.0
}

enum FaceArtist {
    private static let light = Color(red: 1, green: 0.8, blue: 0.7), body = Color(red: 0.95, green: 0.33, blue: 0.12)
    private static let shade = Color(red: 0.55, green: 0.16, blue: 0.05), dusk = Color(red: 0.17, green: 0.05, blue: 0.02), ink = Color(red: 0.09, green: 0.03, blue: 0.01)
    private static let moonShade = Color(white: 0.5)
    private static let ringTilt = -22.0 * .pi / 180

    static func draw(_ pose: FacePose, in canvas: inout GraphicsContext, size: CGFloat) {
        let centre = CGPoint(x: size / 2, y: size * (0.5 + pose.drop))
        let radius = size * 0.325 * pose.scale

        halo(pose, canvas, centre, radius, limit: size * 0.5 - abs(size * pose.drop))
        // The half of the orbit behind the world is drawn first, so the moon really passes behind it.
        orbit(pose, canvas, centre, size, isFront: false)
        var shaped = canvas
        shaped.translateBy(x: centre.x, y: centre.y)
        shaped.scaleBy(x: 1 / pose.stretch.squareRoot(), y: pose.stretch)
        shaped.translateBy(x: -centre.x, y: -centre.y)
        world(shaped, centre, radius, spin: pose.spin)
        var features = shaped
        features.translateBy(x: centre.x, y: centre.y)
        features.rotate(by: .degrees(pose.tilt))
        eyes(pose, features, radius)
        mouth(pose, features, radius)
        orbit(pose, canvas, centre, size, isFront: true)
    }

    private static func circle(_ centre: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
    }

    private static func halo(_ pose: FacePose, _ canvas: GraphicsContext, _ centre: CGPoint, _ radius: CGFloat, limit: CGFloat) {
        let reach = min(radius * 1.5, limit)
        canvas.fill(circle(centre, reach), with: .radialGradient(Gradient(colors: [body.opacity(0.75 * min(1, pose.glow)), body.opacity(0)]),
                                                                 center: centre, startRadius: radius * 0.8, endRadius: reach))
    }

    private static func world(_ canvas: GraphicsContext, _ centre: CGPoint, _ radius: CGFloat, spin: Double) {
        let shape = circle(centre, radius)
        let lit = CGPoint(x: centre.x - radius * 0.42, y: centre.y - radius * 0.48)
        // Lit by one sun: bright on the near side, falling into night on the far one.
        canvas.fill(shape, with: .radialGradient(Gradient(stops: [.init(color: light, location: 0), .init(color: body, location: 0.42), .init(color: shade, location: 0.78), .init(color: dusk, location: 1)]),
                                                 center: lit, startRadius: 0, endRadius: radius * 1.72))
        var surface = canvas
        surface.clip(to: shape)
        // Bands that follow the tilt of the orbit, as on a gas giant. They make it a world rather than a badge.
        for (height, width, strength) in [(-0.62, 0.16, 0.2), (-0.3, 0.07, 0.14), (0.3, 0.2, 0.2), (0.68, 0.12, 0.24)] {
            var band = Path()
            func point(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: centre.x + radius * (x * cos(ringTilt) - y * sin(ringTilt)), y: centre.y + radius * (x * sin(ringTilt) + y * cos(ringTilt)))
            }
            band.move(to: point(-1.1, height - 0.06))
            band.addQuadCurve(to: point(1.1, height - 0.06), control: point(0, height + 0.24))
            surface.stroke(band, with: .color(shade.opacity(strength)), lineWidth: radius * width)
        }
        // Two storms drift past as it turns. They are slow and faint: felt rather than seen.
        for (start, height, width) in [(0.0, 0.52, 0.34), (3.4, -0.5, 0.24)] {
            let turn = spin + start, across = sin(turn)
            guard cos(turn) > 0 else { continue }
            let place = CGPoint(x: centre.x + radius * (across * 0.86 * cos(ringTilt) - height * sin(ringTilt)), y: centre.y + radius * (across * 0.86 * sin(ringTilt) + height * cos(ringTilt)))
            let wide = radius * width * max(0.25, cos(turn))
            surface.fill(Path(ellipseIn: CGRect(x: place.x - wide / 2, y: place.y - radius * 0.06, width: wide, height: radius * 0.12)), with: .color(shade.opacity(0.4 * cos(turn))))
        }
        surface.addFilter(.blur(radius: radius * 0.12))
        surface.fill(Path(ellipseIn: CGRect(x: centre.x - radius * 0.76, y: centre.y - radius * 0.84, width: radius * 0.72, height: radius * 0.4)), with: .color(.white.opacity(0.42)))
        // A thin line of starlight on the dark edge keeps it apart from the black behind.
        canvas.stroke(circle(centre, radius - radius * 0.02), with: .linearGradient(Gradient(colors: [.clear, light.opacity(0.4)]), startPoint: lit,
                                                                                   endPoint: CGPoint(x: centre.x + radius * 0.75, y: centre.y + radius * 0.75)), lineWidth: radius * 0.04)
    }

    private static func eyes(_ pose: FacePose, _ canvas: GraphicsContext, _ radius: CGFloat) {
        let shift = CGSize(width: pose.lookX * radius * 0.2, height: pose.lookY * radius * 0.2)
        for side in [-1.0, 1.0] {
            let growth = pose.eyeSize * (1 + side * pose.curious)
            let width = radius * 0.27 * growth
            let centre = CGPoint(x: side * radius * 0.37 + shift.width, y: -radius * 0.04 + shift.height)
            // One shape at a time. The eye closes first and opens again as a smile or a lid, so the two are never seen together.
            let arch = min(1, abs(pose.eyeArch)), rest = min(1, max(0, pose.rest)), closed = max(arch, rest)

            if closed < 0.5 {
                let open = pose.eyeOpen * (1 - closed * 2), height = max(radius * 0.09, radius * 0.56 * growth * open)
                let rect = CGRect(x: centre.x - width / 2, y: centre.y - height / 2, width: width, height: height)
                canvas.fill(Path(roundedRect: rect, cornerRadius: min(width, height) / 2), with: .color(ink))
                // A glint makes the eye look wet rather than painted on.
                if open > 0.5 {
                    canvas.fill(circle(CGPoint(x: centre.x - width * 0.14, y: centre.y - height * 0.24), width * 0.17), with: .color(.white.opacity(0.9)))
                }
                continue
            }
            // From a flat line to its full curve.
            let bend = (closed - 0.5) * 2, half = radius * 0.2, isLid = rest > arch
            let rise = radius * (isLid ? -0.13 : pose.eyeArch > 0 ? 0.26 : -0.03) * bend, slope = !isLid && pose.eyeArch < 0 ? side * radius * 0.1 * bend : 0
            var path = Path()
            path.move(to: CGPoint(x: centre.x - half, y: centre.y + rise * 0.35 - slope))
            path.addQuadCurve(to: CGPoint(x: centre.x + half, y: centre.y + rise * 0.35 + slope), control: CGPoint(x: centre.x, y: centre.y - rise * 1.3))
            canvas.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: radius * (isLid ? 0.11 : 0.15), lineCap: .round))
        }
    }

    private static func mouth(_ pose: FacePose, _ canvas: GraphicsContext, _ radius: CGFloat) {
        let x = pose.lookX * radius * 0.12, y = radius * 0.46 + pose.lookY * radius * 0.08
        if pose.blush > 0.02 {
            var cheeks = canvas
            cheeks.addFilter(.blur(radius: radius * 0.07))
            for side in [-1.0, 1.0] { cheeks.fill(Path(ellipseIn: CGRect(x: side * radius * 0.6 + x - radius * 0.15, y: radius * 0.2, width: radius * 0.3, height: radius * 0.17)), with: .color(light.opacity(0.75 * min(1, pose.blush)))) }
        }
        if pose.mouthOpen > 0.06 {
            let open = min(1, pose.mouthOpen), wide = radius * (0.17 + 0.1 * open + 0.1 * max(0, pose.smile)), tall = radius * 0.34 * open
            canvas.fill(Path(ellipseIn: CGRect(x: x - wide / 2, y: y - tall * 0.3, width: wide, height: tall)), with: .color(ink))
            return
        }
        let strength = min(1, abs(pose.smile) * 1.6)
        guard strength > 0.05 else { return }
        let half = radius * (0.12 + 0.1 * min(1, abs(pose.smile)))
        var path = Path()
        path.move(to: CGPoint(x: x - half, y: y))
        path.addQuadCurve(to: CGPoint(x: x + half, y: y), control: CGPoint(x: x, y: y + radius * 0.26 * pose.smile))
        if pose.tongue > 0.05 {
            let long = radius * 0.17 * min(1, pose.tongue)
            canvas.fill(Path(roundedRect: CGRect(x: x + half * 0.15, y: y + radius * 0.02, width: radius * 0.15, height: long), cornerRadius: radius * 0.07), with: .color(light))
        }
        canvas.stroke(path, with: .color(ink.opacity(strength)), style: StrokeStyle(lineWidth: radius * 0.095, lineCap: .round))
    }

    private static func orbit(_ pose: FacePose, _ canvas: GraphicsContext, _ centre: CGPoint, _ size: CGFloat, isFront: Bool) {
        // Wide enough to clear the eyes: the near side passes under the chin.
        let wide = size * 0.435 * pose.moonReach, tall = size * 0.27
        func point(_ angle: Double) -> CGPoint {
            let x = cos(angle) * wide, y = sin(angle) * tall
            return CGPoint(x: centre.x + x * cos(ringTilt) - y * sin(ringTilt), y: centre.y + x * sin(ringTilt) + y * cos(ringTilt))
        }
        let metal = min(1, max(0, pose.goldMoon)), moon = Color(red: 0.92 + 0.08 * metal, green: 0.92 - 0.13 * metal, blue: 0.92 - 0.6 * metal)
        // A trail fades out behind the moon and grows longer with speed.
        let length = min(2.4, 0.5 + pose.moonSpeed * 2.4), pieces = 22
        for index in 0..<pieces {
            let from = pose.moonAngle - length * Double(index + 1) / Double(pieces), to = pose.moonAngle - length * Double(index) / Double(pieces)
            guard (sin((from + to) / 2) >= 0) == isFront else { continue }
            var path = Path()
            path.move(to: point(from))
            path.addLine(to: point(to))
            canvas.stroke(path, with: .color(moon.opacity(0.7 * (1 - Double(index) / Double(pieces)))), style: StrokeStyle(lineWidth: size * 0.032))
        }
        guard (sin(pose.moonAngle) >= 0) == isFront else { return }
        // Slightly larger when nearer.
        let near = size * (0.055 + 0.012 * sin(pose.moonAngle)), place = point(pose.moonAngle)
        canvas.fill(circle(place, near), with: .radialGradient(Gradient(colors: [.white, moon, metal > 0.5 ? Color(red: 0.6, green: 0.4, blue: 0.08) : moonShade]), center: CGPoint(x: place.x - near * 0.4, y: place.y - near * 0.4),
                                                               startRadius: 0, endRadius: near * 2.1))
    }
}

/// The space Spaceleap lives in. Stars drift while it waits and streak past while it is on its way.
struct Sky: View {
    var mood: Mood = .idle
    var isPaused = false
    /// The user's voice, which lights the stars it passes.
    var voice: VoiceTrace?
    var isCalm = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @LocalFaceState private var flight = Flight()

    var body: some View {
        ZStack {
            // The colours never change, so they are drawn once. Only the stars are redrawn, and slowly while they drift.
            Canvas { canvas, area in SkyArtist.backdrop(in: &canvas, area: area) }.drawingGroup()
            TimelineView(.animation(minimumInterval: speed > 30 || !isCalm ? 1 / 30 : 1 / 12, paused: isPaused || reduceMotion)) { context in
                Canvas { canvas, area in
                    flight.move(to: speed, at: context.date.timeIntervalSinceReferenceDate)
                    SkyArtist.stars(in: &canvas, area: area, distance: flight.distance, speed: flight.speed, voice: voice)
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// Points per second for the nearest stars.
    private var speed: Double {
        switch mood {
        case .working: 420
        case .thinking: 120
        case .happy: 60
        case .paused, .sad: 2
        default: 9
        }
    }
}

final class Flight {
    private(set) var distance = 0.0, speed = 9.0
    private var last = 0.0

    func move(to target: Double, at now: Double) {
        let elapsed = last == 0 ? 0 : min(now - last, 0.1)
        last = now
        speed += (target - speed) * (1 - exp(-elapsed * 3.5))
        distance += speed * elapsed
    }
}

enum SkyArtist {
    static let night = [Color(white: 0.115), Color(white: 0.05), Color(white: 0.02)]
    private static let sunlight = Color(red: 0.98, green: 0.41, blue: 0.18)

    static func backdrop(in canvas: inout GraphicsContext, area: CGSize) {
        let whole = Path(CGRect(origin: .zero, size: area))
        canvas.fill(whole, with: .linearGradient(Gradient(colors: night), startPoint: .zero, endPoint: CGPoint(x: area.width, y: area.height)))
        // A little of the character's light, and a pale far-off glow.
        canvas.fill(whole, with: .radialGradient(Gradient(colors: [sunlight.opacity(0.13), .clear]), center: CGPoint(x: 34, y: area.height / 2), startRadius: 0, endRadius: 130))
        canvas.fill(whole, with: .radialGradient(Gradient(colors: [.white.opacity(0.07), .clear]), center: CGPoint(x: area.width * 0.86, y: 0), startRadius: 0, endRadius: area.width * 0.42))
    }

    static func stars(in canvas: inout GraphicsContext, area: CGSize, distance: Double, speed: Double, voice: VoiceTrace? = nil) {
        var random = Steady(seed: 7)
        let count = Int(min(90, max(30, area.width * area.height / 700)))
        for _ in 0..<count {
            let x = random.next(), y = random.next(), depth = 0.25 + 0.75 * random.next() * random.next()
            let span = area.width + 60
            let place = CGPoint(x: (x * span - distance * depth).truncatingRemainder(dividingBy: span), y: y * area.height)
            let left = (place.x < 0 ? place.x + span : place.x) - 30
            let lit = voice?.earlier(min(1, max(0, left / area.width))) ?? 0
            let width = 0.6 + depth * 1.1 + lit * 0.5, trail = min(46, speed * depth * 0.075)
            // Streaks run behind the words, so they are fainter than resting stars.
            let rest = 0.2 + depth * 0.55, colour = Color.white.opacity((rest + (1 - rest) * 0.8 * lit) * (trail < 1.5 ? 1 : 0.45))
            if trail < 1.5 {
                canvas.fill(Path(ellipseIn: CGRect(x: left, y: place.y, width: width, height: width)), with: .color(colour))
            } else {
                var path = Path()
                path.move(to: CGPoint(x: left, y: place.y))
                path.addLine(to: CGPoint(x: left + trail, y: place.y))
                canvas.stroke(path, with: .linearGradient(Gradient(colors: [colour, .clear]), startPoint: CGPoint(x: left, y: place.y), endPoint: CGPoint(x: left + trail, y: place.y)),
                              style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
        }
    }

    /// The same stars every time, so the sky doesn't flicker between frames.
    private struct Steady {
        var state: UInt64
        init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }
        mutating func next() -> Double {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Double(state >> 11) / Double(1 << 53)
        }
    }
}

/// Mid-leap across a night sky, for the app icon.
struct IconArt: View {
    var body: some View {
        Canvas { canvas, area in
            let size = area.width, inset = size * 0.098
            let tile = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
            let shape = Path(roundedRect: tile, cornerRadius: tile.width * 0.225, style: .continuous)
            canvas.clip(to: shape)
            canvas.fill(shape, with: .linearGradient(Gradient(colors: [Color(white: 0.24)] + SkyArtist.night.dropFirst()),
                                                     startPoint: CGPoint(x: size * 0.8, y: 0), endPoint: CGPoint(x: size * 0.3, y: size)))
            for (x, y, r, alpha) in [(0.2, 0.24, 0.0055, 0.85), (0.34, 0.16, 0.0035, 0.5), (0.83, 0.19, 0.0045, 0.7), (0.86, 0.72, 0.004, 0.55), (0.17, 0.5, 0.004, 0.55), (0.74, 0.85, 0.005, 0.6),
                                     (0.5, 0.87, 0.0032, 0.45), (0.62, 0.14, 0.003, 0.4)] {
                canvas.fill(Path(ellipseIn: CGRect(x: size * x, y: size * y, width: size * r * 2, height: size * r * 2)), with: .color(.white.opacity(alpha)))
            }
            // The path of the leap, widening and brightening toward the character.
            let from = CGPoint(x: size * 0.1, y: size * 0.95), bend = CGPoint(x: size * 0.2, y: size * 0.56), to = CGPoint(x: size * 0.52, y: size * 0.47)
            func point(_ t: Double) -> CGPoint {
                CGPoint(x: (1 - t) * (1 - t) * from.x + 2 * (1 - t) * t * bend.x + t * t * to.x, y: (1 - t) * (1 - t) * from.y + 2 * (1 - t) * t * bend.y + t * t * to.y)
            }
            for step in 0..<90 {
                let t = Double(step) / 90, place = point(t), radius = size * (0.012 + 0.15 * t * t)
                canvas.fill(Path(ellipseIn: CGRect(x: place.x - radius, y: place.y - radius, width: radius * 2, height: radius * 2)),
                            with: .color(Color(red: 1, green: 0.4 + 0.14 * t, blue: 0.18 + 0.15 * t).opacity(0.012 + 0.05 * t)))
            }
            var pose = FaceAnimator.target(for: .idle)
            pose.moonAngle = 0.5
            pose.glow = 0.5
            pose.tilt = 9
            pose.lookX = 0.35; pose.lookY = -0.3
            pose.smile = 0.8
            pose.stretch = 1.05
            let side = size * 0.74
            canvas.translateBy(x: size * 0.525 - side / 2, y: size * 0.46 - side / 2)
            FaceArtist.draw(pose, in: &canvas, size: side)
        }
    }
}
