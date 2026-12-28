import Foundation

/// Decides how the character moves: what it feels, what it looks at, and the little things it does on its own.
///
/// Three layers add up. The mood sets a pose. Springs carry the face from pose to pose, so it has weight and overshoots a little, as a
/// living thing does. Gestures, such as a leap or a nod, play on top and pass. Used only while drawing, on the main thread.
final class FaceAnimator {
    enum Gesture {
        case leap, nod, giggle, dizzy, startle, shrug, stretch

        var length: Double {
            switch self {
            case .leap: 0.62
            case .nod: 0.5
            case .giggle: 0.9
            case .dizzy: 2.4
            case .startle: 0.45
            case .shrug: 1.1
            case .stretch: 1.5
            }
        }
    }

    /// Seconds without anything happening until it dozes off.
    private static let drowsy = 40.0

    private var pose = FacePose()
    private var speeds: [Double]
    private var gestures: [(kind: Gesture, start: Double)] = []
    private var waiting: [Gesture] = [.leap]
    private var last = 0.0
    private var mood = Mood.idle
    private var since = 0.0
    private var nextBlink = 0.0
    private var isDouble = false
    private var glance = (x: 0.0, y: 0.0, until: 0.0)
    private var nextWhim = 0.0
    private var loudness = 0.0
    /// When the user was last heard, for nodding once they pause.
    private var heardAt = 0.0
    private var hasListened = false
    private var seen = CGVector.zero
    /// When what it looks at last moved.
    private var seenAt = 0.0
    private var livelyAt = 0.0
    private var pokes: [Double] = []

    /// Each part with how quickly it answers, in seconds, and how firmly it settles. 1 doesn't overshoot at all.
    nonisolated(unsafe) private static let parts: [(path: WritableKeyPath<FacePose, Double>, response: Double, damping: Double)] = [
        (\.eyeOpen, 0.16, 0.9), (\.eyeSize, 0.24, 0.6), (\.eyeArch, 0.22, 0.8), (\.lookX, 0.2, 0.78), (\.lookY, 0.2, 0.78), (\.tilt, 0.42, 0.52), (\.drop, 0.36, 0.6), (\.scale, 0.34, 0.5),
        (\.moonSpeed, 0.7, 1), (\.moonReach, 0.5, 0.6), (\.smile, 0.28, 0.7), (\.glow, 0.4, 1), (\.curious, 0.3, 0.6), (\.rest, 0.5, 1), (\.mouthOpen, 0.09, 0.9), (\.tongue, 0.3, 0.7), (\.blush, 0.5, 1),
        (\.goldMoon, 0.5, 1),
    ]

    init() { speeds = Array(repeating: 0, count: Self.parts.count) }

    func play(_ gesture: Gesture) { waiting.append(gesture) }

    /// Once is a tickle. Four times in a row makes it dizzy.
    func poke() {
        pokes = pokes.filter { $0 > last - 3 } + [last]
        if pokes.count >= 4 {
            pokes = []
            waiting.append(.dizzy)
        } else { waiting.append(.giggle) }
    }

    func step(to new: Mood, level: Double, around: Surroundings, at now: Double, still: Bool) -> FacePose {
        let elapsed = last == 0 ? 0 : min(now - last, 0.1)
        last = now
        if nextWhim == 0 { (nextWhim, livelyAt) = (now + 9, now) }
        if new != mood { changed(to: new, now) }
        loudness += (level - loudness) * min(1, elapsed * (level > loudness ? 24 : 9))
        // Joy and disappointment pass. The result stays readable beside the face.
        let age = now - since, shown: Mood = (mood == .happy && age > 2.6) || (mood == .sad && age > 5) ? .idle : mood
        if let target = around.target, hypot(target.dx - seen.dx, target.dy - seen.dy) > 0.04 { (seen, seenAt) = (target, now) }
        if ![.idle, .paused].contains(shown) || around.isTouched || around.isTalking || !waiting.isEmpty { livelyAt = now }
        let isAsleep = now - livelyAt > Self.drowsy

        var target = Self.target(for: shown)
        target.goldMoon = around.isTrusted ? 1 : 0
        if still {
            // The mood is still shown, but nothing moves by itself.
            target.moonAngle = pose.moonAngle
            waiting = []
            pose = target
            return pose
        }
        live(&target, shown, around, age: age, now, isAsleep: isAsleep)

        // Small steps keep the springs steady when a frame comes late.
        var left = elapsed
        while left > 0 {
            let dt = min(left, 1 / 120)
            for (index, part) in Self.parts.enumerated() {
                let stiffness = pow(2 * .pi / part.response, 2), drag = 4 * .pi * part.damping / part.response
                speeds[index] += (stiffness * (target[keyPath: part.path] - pose[keyPath: part.path]) - drag * speeds[index]) * dt
                pose[keyPath: part.path] += speeds[index] * dt
            }
            left -= dt
        }
        pose.moonAngle = (pose.moonAngle + elapsed * pose.moonSpeed * 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi)
        pose.spin = (pose.spin + elapsed * (0.1 + pose.moonSpeed * 0.7)).truncatingRemainder(dividingBy: 2 * .pi)

        var result = pose
        for gesture in waiting { gestures.append((gesture, now)) }
        waiting = []
        gestures.removeAll { now - $0.start > $0.kind.length }
        for gesture in gestures { Self.perform(gesture.kind, at: (now - gesture.start) / gesture.kind.length, &result) }
        if !isAsleep { blink(&result, now) }
        result.scale = min(1.2, max(0.8, result.scale))
        return result
    }

    private func changed(to new: Mood, _ now: Double) {
        let old = mood
        (mood, since) = (new, now)
        // Spoken to out of nowhere, it perks up. Out of sleep it jumps.
        if new == .listening { waiting.append(now - livelyAt > Self.drowsy ? .startle : .nod); hasListened = false }
        if new == .asking { waiting.append(.startle) }
        if new == .sad { waiting.append(.shrug) }
        if new == .paused, old == .working { glance = (0, 0, now + 1.5) }
    }

    /// Breathing, looking around and reacting. Changes the pose that is aimed for.
    private func live(_ target: inout FacePose, _ shown: Mood, _ around: Surroundings, age: Double, _ now: Double, isAsleep: Bool) {
        // Always a breath. It is what tells a creature from a picture of one.
        let breath = sin(now * (isAsleep ? 1.1 : 1.9))
        target.scale += breath * (isAsleep ? 0.022 : 0.012)
        target.drop += breath * 0.008

        // What it sees. Something that moves holds its eye for a while.
        let isDrawn = around.isTouched || now - seenAt < 2.2
        func look(_ strength: Double) {
            target.lookX += seen.dx * strength
            target.lookY += seen.dy * strength
            // The head follows the eyes a little.
            target.tilt += seen.dx * strength * 4
        }
        switch shown {
        case .idle, .paused:
            if isAsleep {
                target.rest = 1
                target.eyeOpen = 0.1
                target.tilt = 7
                target.drop += 0.03
                target.moonSpeed = 0.025
                target.glow = 0.12
                target.smile = 0.25
                return
            }
            if isDrawn { look(0.95) } else {
                if now > glance.until {
                    let away = Double.random(in: 0...1) < 0.45
                    glance = (away ? .random(in: -0.7...0.7) : 0, away ? .random(in: -0.35...0.3) : 0, now + .random(in: 1.1...3.2))
                }
                target.lookX += glance.x
                target.lookY += glance.y
                target.tilt += glance.x * 3
            }
            if now > nextWhim {
                nextWhim = now + .random(in: 11...22)
                waiting.append(Bool.random() ? .stretch : .leap)
            }
        case .listening:
            if around.hearsOther {
                // Not for it. It looks elsewhere until the user speaks again.
                target.lookX = 0.75
                target.lookY = -0.35
                target.eyeOpen = 0.7
                target.eyeSize = 1
                target.smile = 0.1
                target.glow = 0.25
                return
            }
            target.scale += loudness * 0.09
            target.eyeSize += loudness * 0.14
            target.glow += loudness * 0.6
            target.moonReach += loudness * 0.08
            // It leans in toward whoever speaks, and is all ears.
            target.tilt += 5 * min(1, loudness * 3) * sin(now * 0.9)
            if isDrawn, loudness < 0.1 { look(0.5) }
            if loudness > 0.16 { (heardAt, hasListened) = (now, true) }
            // A nod once the user pauses says: got that.
            if hasListened, now - heardAt > 0.45 { hasListened = false; waiting.append(.nod) }
        case .thinking:
            // The eyes follow the moon round.
            target.lookX = cos(pose.moonAngle) * 0.85
            target.lookY = -0.35 + sin(pose.moonAngle) * 0.4
            // A long thought changes sides now and then, narrows the eyes and hums.
            if age > 6 {
                let side = sin(now * 0.55)
                target.tilt = 9 * side
                target.eyeOpen = 0.78 + 0.14 * sin(now * 0.8)
                target.curious = 0.16 * side
                target.smile = 0.12 * sin(now * 1.7)
            }
        case .working:
            // It watches its own hand.
            if around.target != nil { look(0.95) } else { target.lookX = sin(now * 2.1) * 0.55 }
            if around.isDrawing {
                target.tongue = 1
                target.smile = 0.4
                target.eyeOpen = 0.74
                target.tilt += 5
            }
        case .asking:
            target.tilt += sin(now * 1.8) * 2.5
            if around.isTouched { look(0.6) }
        case .happy:
            target.drop -= abs(sin(age * 7)) * 0.07 * max(0, 1 - age / 1.2)
            target.tilt += sin(age * 9) * 6 * max(0, 1 - age / 1.4)
        case .typing:
            // Following the letters as they come.
            target.lookX += 0.12 * sin(now * 3.1)
        case .sad: break
        }
        if around.isTouched, [.idle, .listening, .paused].contains(shown) {
            target.eyeSize += 0.1
            target.smile = max(target.smile, 0.7)
            target.blush = 0.6
        }
        if around.isTalking {
            // Two uneven rhythms look like syllables. One would look like chewing.
            target.mouthOpen = max(0, 0.45 + 0.4 * sin(now * 17) + 0.3 * sin(now * 27.3))
        }
    }

    private func blink(_ pose: inout FacePose, _ now: Double) {
        let length = 0.15
        if nextBlink == 0 { nextBlink = now + 1.5 }
        if now > nextBlink + length {
            // Now and then twice in a row.
            isDouble = !isDouble && Double.random(in: 0...1) < 0.18
            nextBlink = now + (isDouble ? 0.09 : .random(in: 1.9...5.2))
        }
        if now > nextBlink { pose.eyeOpen *= abs(1 - (now - nextBlink) / (length / 2)) }
    }

    /// `time` runs from 0 to 1.
    private static func perform(_ gesture: Gesture, at time: Double, _ pose: inout FacePose) {
        let fade = sin(min(1, time) * .pi)
        switch gesture {
        case .leap: leap(at: time, &pose)
        case .nod:
            let dip = sin(time * .pi) * (time < 0.5 ? 1 : 0.8)
            pose.drop += 0.05 * dip
            pose.lookY += 0.5 * dip
            pose.stretch *= 1 - 0.05 * dip
        case .giggle:
            pose.eyeArch = max(pose.eyeArch, min(1, fade * 2.2))
            pose.smile = max(pose.smile, fade)
            pose.blush = max(pose.blush, fade)
            pose.tilt += sin(time * 34) * 7 * (1 - time)
            pose.stretch *= 1 + sin(time * 34) * 0.07 * (1 - time)
        case .dizzy:
            let much = min(1, (1 - time) * 1.6)
            pose.lookX = cos(time * 26) * 0.95 * much
            pose.lookY = sin(time * 26) * 0.7 * much
            pose.tilt += sin(time * 15) * 15 * much
            pose.curious += 0.25 * much
            pose.mouthOpen = max(pose.mouthOpen, 0.45 * much)
            pose.moonReach += 0.05 * sin(time * 40) * much
        case .startle:
            pose.eyeSize *= 1 + 0.2 * fade
            pose.drop -= 0.055 * fade
            pose.stretch *= 1 + 0.08 * fade
            pose.rest *= 1 - fade
        case .shrug:
            pose.tilt += sin(time * 4 * .pi) * 8 * (1 - time)
            pose.drop += 0.02 * fade
        case .stretch:
            // Up on its toes, eyes shut with pleasure, and back.
            pose.stretch *= 1 + 0.09 * fade
            pose.drop -= 0.03 * fade
            pose.rest = max(pose.rest, min(1, fade * 1.6))
            pose.tilt += sin(time * 2 * .pi) * 6
        }
    }

    /// Crouch, spring up, land softly.
    private static func leap(at time: Double, _ pose: inout FacePose) {
        switch time {
        case ..<0.2:
            let crouch = sin(time / 0.2 * .pi / 2)
            pose.stretch *= 1 - 0.16 * crouch
            pose.drop += 0.035 * crouch
        case ..<0.78:
            let flight = (time - 0.2) / 0.58
            pose.drop -= 0.13 * sin(flight * .pi) - 0.035 * (1 - flight)
            pose.stretch *= 1 + 0.13 * cos(flight * .pi / 2)
            pose.glow += 0.35 * sin(flight * .pi)
            pose.lookY -= 0.5 * sin(flight * .pi)
        case ..<1:
            pose.stretch *= 1 - 0.1 * sin((time - 0.78) / 0.22 * .pi)
        default: break
        }
    }

    static func target(for mood: Mood) -> FacePose {
        var pose = FacePose()
        switch mood {
        case .idle: pose.smile = 0.4
        case .listening:
            pose.eyeSize = 1.16; pose.glow = 0.5; pose.moonSpeed = 0.14; pose.lookY = -0.1; pose.smile = 0.3
        case .typing:
            pose.lookX = 0.75; pose.lookY = 0.15; pose.eyeOpen = 0.88; pose.moonSpeed = 0.1; pose.smile = 0.2
        case .thinking:
            pose.moonSpeed = 0.85; pose.eyeOpen = 0.9; pose.tilt = -4; pose.glow = 0.45
        case .working:
            pose.moonSpeed = 0.45; pose.eyeOpen = 0.68; pose.eyeSize = 1.05; pose.smile = 0.2; pose.glow = 0.4
        case .paused:
            pose.eyeOpen = 0.42; pose.moonSpeed = 0.02; pose.glow = 0.12
        case .asking:
            pose.tilt = 11; pose.curious = 0.2; pose.lookX = 0.2; pose.lookY = -0.25; pose.moonSpeed = 0.05; pose.glow = 0.5
        case .happy:
            pose.eyeArch = 1; pose.smile = 1; pose.moonSpeed = 0.7; pose.glow = 0.75; pose.scale = 1.05; pose.blush = 0.8
        case .sad:
            pose.eyeArch = -1; pose.smile = -0.8; pose.drop = 0.05; pose.moonSpeed = 0.03; pose.moonReach = 0.94; pose.glow = 0.1; pose.scale = 0.95; pose.tilt = -6
        }
        return pose
    }
}
