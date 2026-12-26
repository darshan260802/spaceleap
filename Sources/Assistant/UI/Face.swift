import SwiftUI

/// What the face is showing.
enum Mood: Equatable {
    case idle, listening, typing, thinking, working, paused, asking, happy, sad
}

/// The app's character: a small glowing world with a moon in orbit. The eyes say what it is paying attention to and
/// the moon says how busy it is.
struct Face: View {
    var mood: Mood = .idle
    /// Loudness of the user's voice, 0 to 1.
    var level: Float = 0
    var size: CGFloat = 40
    /// A hidden window would otherwise go on drawing and use the battery for nothing.
    var isPaused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @LocalFaceState private var animator = FaceAnimator()

    var body: some View {
        TimelineView(.animation(minimumInterval: isCalm ? 1 / 30 : 1 / 60, paused: isPaused)) { context in
            Canvas { canvas, area in
                let look = animator.step(to: mood, level: Double(level), at: context.date.timeIntervalSinceReferenceDate, still: reduceMotion)
                FaceArtist.draw(look, in: &canvas, size: min(area.width, area.height))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var isCalm: Bool { [.idle, .paused, .typing, .asking].contains(mood) || (mood == .listening && level < 0.05) }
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
    /// Turns per second.
    var moonSpeed = 0.08
    var moonReach = 1.0
    var smile = 0.0, glow = 0.3
    /// How much larger one eye is than the other, for a curious look.
    var curious = 0.0
    var moonAngle = 0.6

    fileprivate mutating func ease(to target: FacePose, by amount: Double) {
        func blend(_ path: WritableKeyPath<FacePose, Double>) { self[keyPath: path] += (target[keyPath: path] - self[keyPath: path]) * amount }
        for path: WritableKeyPath<FacePose, Double> in [\.eyeOpen, \.eyeSize, \.eyeArch, \.lookX, \.lookY, \.tilt, \.drop, \.scale, \.moonSpeed, \.moonReach, \.smile, \.glow, \.curious] {
            blend(path)
        }
    }
}

/// Used only while drawing, on the main thread.
final class FaceAnimator {
    private var pose = FacePose()
    private var last = 0.0
    private var mood = Mood.idle
    private var since = 0.0
    private var nextBlink = 0.0
    private var glance = (x: 0.0, y: 0.0, until: 0.0)
    private var loudness = 0.0

    func step(to new: Mood, level: Double, at now: Double, still: Bool) -> FacePose {
        let elapsed = last == 0 ? 0 : min(now - last, 0.1)
        last = now
        if new != mood { mood = new; since = now }
        loudness += (level - loudness) * min(1, elapsed * (level > loudness ? 24 : 9))
        // Joy and disappointment pass. The result stays readable beside the face.
        let age = now - since
        let shown: Mood = (mood == .happy && age > 2.6) || (mood == .sad && age > 5) ? .idle : mood

        var target = Self.target(for: shown)
        if still {
            target.moonAngle = pose.moonAngle
            pose = target
            return pose
        }
        switch shown {
        case .idle, .paused:
            if now > glance.until {
                let away = Double.random(in: 0...1) < 0.4
                glance = (away ? .random(in: -0.6...0.6) : 0, away ? .random(in: -0.3...0.3) : 0, now + .random(in: 1.2...3.5))
            }
            target.lookX += glance.x
            target.lookY += glance.y
            target.drop += sin(now * 1.5) * 0.012
        case .listening:
            target.scale += loudness * 0.09
            target.eyeSize += loudness * 0.16
            target.glow += loudness * 0.6
            target.moonReach += loudness * 0.08
        case .thinking:
            // The eyes follow the moon round.
            target.lookX = cos(pose.moonAngle) * 0.85
            target.lookY = -0.35 + sin(pose.moonAngle) * 0.4
        case .working:
            target.lookX = sin(now * 2.1) * 0.55
        case .asking:
            target.tilt += sin(now * 1.8) * 2.5
        case .happy:
            target.drop -= abs(sin(age * 7)) * 0.07 * max(0, 1 - age / 1.2)
        case .sad, .typing: break
        }
        // Quick enough to feel alive, slow enough to be seen changing.
        pose.ease(to: target, by: 1 - exp(-elapsed * 11))
        pose.moonAngle = (pose.moonAngle + elapsed * pose.moonSpeed * 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi)

        var result = pose
        if now > nextBlink + 0.16 { nextBlink = now + .random(in: 2.2...5.5) }
        if now > nextBlink { result.eyeOpen *= abs(1 - (now - nextBlink) / 0.08) }
        return result
    }

    static func target(for mood: Mood) -> FacePose {
        var pose = FacePose()
        switch mood {
        case .idle: pose.smile = 0.35
        case .listening:
            pose.eyeSize = 1.16; pose.glow = 0.5; pose.moonSpeed = 0.14; pose.lookY = -0.1; pose.smile = 0.2
        case .typing:
            pose.lookX = 0.8; pose.lookY = 0.15; pose.eyeOpen = 0.85; pose.moonSpeed = 0.1
        case .thinking:
            pose.moonSpeed = 0.85; pose.eyeOpen = 0.9; pose.tilt = -4; pose.glow = 0.45
        case .working:
            pose.moonSpeed = 0.45; pose.eyeOpen = 0.62; pose.eyeSize = 1.05; pose.smile = 0.15; pose.glow = 0.4
        case .paused:
            pose.eyeOpen = 0.42; pose.moonSpeed = 0.02; pose.glow = 0.12
        case .asking:
            pose.tilt = 11; pose.curious = 0.2; pose.lookX = 0.2; pose.lookY = -0.25; pose.moonSpeed = 0.05; pose.glow = 0.5
        case .happy:
            pose.eyeArch = 1; pose.smile = 1; pose.moonSpeed = 0.7; pose.glow = 0.75; pose.scale = 1.04
        case .sad:
            pose.eyeArch = -1; pose.smile = -0.8; pose.drop = 0.05; pose.moonSpeed = 0.03; pose.moonReach = 0.94; pose.glow = 0.1; pose.scale = 0.96
        }
        return pose
    }
}

enum FaceArtist {
    private static let light = Color(red: 1, green: 0.76, blue: 0.52), body = Color(red: 0.96, green: 0.45, blue: 0.22)
    private static let shade = Color(red: 0.55, green: 0.15, blue: 0.06), ink = Color(red: 0.13, green: 0.05, blue: 0.03)
    private static let moon = Color(red: 1, green: 0.93, blue: 0.84)
    private static let ringTilt = -22.0 * .pi / 180

    static func draw(_ pose: FacePose, in canvas: inout GraphicsContext, size: CGFloat) {
        let centre = CGPoint(x: size / 2, y: size * (0.5 + pose.drop))
        let radius = size * 0.325 * pose.scale

        halo(pose, canvas, centre, radius, limit: size * 0.5 - abs(size * pose.drop))
        // The half of the orbit behind the world is drawn first, so the moon really passes behind it.
        orbit(pose, canvas, centre, size, isFront: false)
        world(canvas, centre, radius)
        var features = canvas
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

    private static func world(_ canvas: GraphicsContext, _ centre: CGPoint, _ radius: CGFloat) {
        let shape = circle(centre, radius)
        let lit = CGPoint(x: centre.x - radius * 0.4, y: centre.y - radius * 0.5)
        canvas.fill(shape, with: .radialGradient(Gradient(stops: [.init(color: light, location: 0), .init(color: body, location: 0.52), .init(color: shade, location: 1)]),
                                                 center: lit, startRadius: 0, endRadius: radius * 1.75))
        // Light catching the far edge.
        var edge = canvas
        edge.clip(to: shape)
        edge.addFilter(.blur(radius: radius * 0.1))
        edge.stroke(circle(CGPoint(x: centre.x - radius * 0.03, y: centre.y - radius * 0.04), radius), with: .color(light.opacity(0.5)), lineWidth: radius * 0.1)
        edge.fill(Path(ellipseIn: CGRect(x: centre.x - radius * 0.72, y: centre.y - radius * 0.86, width: radius * 0.8, height: radius * 0.42)), with: .color(.white.opacity(0.5)))
    }

    private static func eyes(_ pose: FacePose, _ canvas: GraphicsContext, _ radius: CGFloat) {
        let shift = CGSize(width: pose.lookX * radius * 0.2, height: pose.lookY * radius * 0.2)
        for side in [-1.0, 1.0] {
            let growth = pose.eyeSize * (1 + side * pose.curious)
            let width = radius * 0.27 * growth
            let height = max(radius * 0.07, radius * 0.56 * growth * pose.eyeOpen)
            let centre = CGPoint(x: side * radius * 0.37 + shift.width, y: -radius * 0.04 + shift.height)
            let arch = abs(pose.eyeArch)

            if arch < 1 {
                let rect = CGRect(x: centre.x - width / 2, y: centre.y - height / 2, width: width, height: height)
                canvas.fill(Path(roundedRect: rect, cornerRadius: min(width, height) / 2), with: .color(ink.opacity(1 - arch)))
                // A glint makes the eye look wet rather than painted on.
                if pose.eyeOpen > 0.5 {
                    canvas.fill(circle(CGPoint(x: centre.x - width * 0.14, y: centre.y - height * 0.24), width * 0.17), with: .color(.white.opacity(0.9 * (1 - arch))))
                }
            }
            if arch > 0.02 {
                let half = radius * 0.21, rise = radius * 0.26 * (pose.eyeArch > 0 ? 1 : -0.1)
                let slope = pose.eyeArch < 0 ? side * radius * 0.1 : 0
                var path = Path()
                path.move(to: CGPoint(x: centre.x - half, y: centre.y + rise * 0.35 - slope))
                path.addQuadCurve(to: CGPoint(x: centre.x + half, y: centre.y + rise * 0.35 + slope), control: CGPoint(x: centre.x, y: centre.y - rise * 1.3))
                canvas.stroke(path, with: .color(ink.opacity(arch)), style: StrokeStyle(lineWidth: radius * 0.15, lineCap: .round))
            }
        }
    }

    private static func mouth(_ pose: FacePose, _ canvas: GraphicsContext, _ radius: CGFloat) {
        let strength = min(1, abs(pose.smile) * 1.6)
        guard strength > 0.05 else { return }
        let x = pose.lookX * radius * 0.12, y = radius * 0.46 + pose.lookY * radius * 0.08
        let half = radius * (0.12 + 0.1 * abs(pose.smile))
        var path = Path()
        path.move(to: CGPoint(x: x - half, y: y))
        path.addQuadCurve(to: CGPoint(x: x + half, y: y), control: CGPoint(x: x, y: y + radius * 0.26 * pose.smile))
        canvas.stroke(path, with: .color(ink.opacity(strength)), style: StrokeStyle(lineWidth: radius * 0.095, lineCap: .round))
    }

    private static func orbit(_ pose: FacePose, _ canvas: GraphicsContext, _ centre: CGPoint, _ size: CGFloat, isFront: Bool) {
        // Wide enough to clear the eyes: the near side passes under the chin.
        let wide = size * 0.435 * pose.moonReach, tall = size * 0.27
        func point(_ angle: Double) -> CGPoint {
            let x = cos(angle) * wide, y = sin(angle) * tall
            return CGPoint(x: centre.x + x * cos(ringTilt) - y * sin(ringTilt), y: centre.y + x * sin(ringTilt) + y * cos(ringTilt))
        }
        // A trail fades out behind the moon and grows longer with speed.
        let length = min(2.4, 0.5 + pose.moonSpeed * 2.4), pieces = 22
        for index in 0..<pieces {
            let from = pose.moonAngle - length * Double(index + 1) / Double(pieces), to = pose.moonAngle - length * Double(index) / Double(pieces)
            guard (sin((from + to) / 2) >= 0) == isFront else { continue }
            var path = Path()
            path.move(to: point(from))
            path.addLine(to: point(to))
            canvas.stroke(path, with: .color(body.opacity(0.85 * (1 - Double(index) / Double(pieces)))), style: StrokeStyle(lineWidth: size * 0.032))
        }
        guard (sin(pose.moonAngle) >= 0) == isFront else { return }
        // Slightly larger when nearer.
        let near = size * (0.055 + 0.012 * sin(pose.moonAngle)), place = point(pose.moonAngle)
        canvas.fill(circle(place, near), with: .radialGradient(Gradient(colors: [.white, moon, body]), center: CGPoint(x: place.x - near * 0.4, y: place.y - near * 0.4),
                                                               startRadius: 0, endRadius: near * 2.1))
    }
}

/// The face at rest on a night sky, for the app icon.
struct IconArt: View {
    var body: some View {
        Canvas { canvas, area in
            let size = area.width, inset = size * 0.098
            let tile = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
            let shape = Path(roundedRect: tile, cornerRadius: tile.width * 0.225, style: .continuous)
            canvas.clip(to: shape)
            canvas.fill(shape, with: .radialGradient(Gradient(colors: [Color(red: 0.25, green: 0.15, blue: 0.3), Color(red: 0.09, green: 0.06, blue: 0.15), Color(red: 0.03, green: 0.02, blue: 0.06)]),
                                                     center: CGPoint(x: size * 0.42, y: size * 0.36), startRadius: 0, endRadius: size * 0.62))
            for (x, y, r, alpha) in [(0.2, 0.24, 0.0045, 0.8), (0.31, 0.17, 0.003, 0.5), (0.8, 0.2, 0.004, 0.7), (0.85, 0.72, 0.003, 0.5), (0.18, 0.7, 0.0035, 0.55), (0.72, 0.84, 0.0045, 0.6),
                                     (0.36, 0.85, 0.0028, 0.45), (0.66, 0.15, 0.0026, 0.4)] {
                canvas.fill(Path(ellipseIn: CGRect(x: size * x, y: size * y, width: size * r * 2, height: size * r * 2)), with: .color(.white.opacity(alpha)))
            }
            var pose = FaceAnimator.target(for: .idle)
            pose.moonAngle = 0.62
            pose.glow = 0.55
            let side = size * 0.86
            canvas.translateBy(x: (size - side) / 2, y: (size - side) / 2)
            FaceArtist.draw(pose, in: &canvas, size: side)
        }
    }
}
