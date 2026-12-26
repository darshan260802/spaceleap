import AppKit
import CoreText
import SwiftUI

/// The compiler plugin behind `@State` ships only with Xcode. This names the same property wrapper directly.
typealias LocalState = SwiftUI.State

enum Theme {
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1.0, green: 0.52, blue: 0.33, alpha: 1)
            : NSColor(srgbRed: 0.85, green: 0.33, blue: 0.13, alpha: 1)
    })

    /// Dark enough for white text in both appearances.
    static let fill = Color(red: 0.78, green: 0.28, blue: 0.08)

    static func registerFonts() {
        for name in ["Figtree", "GeistMono"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

/// Launcher buttons keep their colour when MacBot is not the active app, which is most of the time it is working.
struct LauncherButton: ButtonStyle {
    var isPrimary = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.ui(13.5, .medium))
            .foregroundStyle(isPrimary && isEnabled ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 14).frame(minWidth: 32, minHeight: 32)
            .background(isPrimary && isEnabled ? AnyShapeStyle(Theme.fill) : AnyShapeStyle(.primary.opacity(0.1)), in: .capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
            .contentShape(.capsule)
    }
}

extension Font {
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .custom("Figtree", size: size).weight(weight) }
    static func code(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .custom("Geist Mono", size: size).weight(weight) }
}

/// MacBot's mark: an open orbit with a point in its gap. It turns while MacBot works.
struct Mark: View {
    var size: CGFloat = 22
    var isActive = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !isActive)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            ZStack {
                Circle().trim(from: 0.09, to: 0.91)
                    .stroke(.primary, style: StrokeStyle(lineWidth: size * 0.135, lineCap: .round))
                    .padding(size * 0.12)
                Circle().fill(Theme.accent)
                    .frame(width: size * 0.25)
                    .offset(x: size * 0.38)
            }
            .rotationEffect(.degrees(isActive && !reduceMotion ? time.truncatingRemainder(dividingBy: 1.4) / 1.4 * 360 - 45 : -45))
            .opacity(isActive && reduceMotion ? 0.65 + 0.35 * sin(time * 3) : 1)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    static var menuBarImage: NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let ring = NSBezierPath()
            ring.appendArc(withCenter: NSPoint(x: 9, y: 9), radius: 6, startAngle: 77, endAngle: 13)
            ring.lineWidth = 2
            ring.lineCapStyle = .round
            NSColor.black.setStroke()
            ring.stroke()
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: 11.4, y: 11.4, width: 3.8, height: 3.8)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}
