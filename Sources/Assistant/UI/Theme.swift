import AppKit
import CoreText
import SwiftUI

typealias LocalState = LocalFaceState

/// Black, white and silver. Orange belongs to the character and what it draws. Gold is only for warnings the user needs to see.
enum Theme {
    private static func shade(light: CGFloat, dark: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: dark, alpha: 1) : NSColor(white: light, alpha: 1) })
    }

    static let accent = shade(light: 0.16, dark: 0.9)
    /// The main button, and the text on it.
    static let fill = shade(light: 0.1, dark: 0.96), onFill = shade(light: 1, dark: 0.06)
    /// Behind a switch's white knob, so it must never be close to white.
    static let track = shade(light: 0.2, dark: 0.5)
    static let warning = Color(nsColor: NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 1, green: 0.8, blue: 0.36, alpha: 1) : NSColor(srgbRed: 0.58, green: 0.38, blue: 0, alpha: 1)
    })

    /// Quieter text on the night sky. The system's secondary grey is too dim there.
    static let faint = Color.white.opacity(0.68)

    /// Starlight along the edge of the pill.
    static let horizon = LinearGradient(colors: [.white.opacity(0.42), .white.opacity(0.1), .white.opacity(0.26)], startPoint: .topLeading, endPoint: .bottomTrailing)

    /// The character's orange, a little lighter, so lines and words in it can be read on black.
    static let orange = Color(red: 1, green: 0.47, blue: 0.24)

    static func registerFonts() {
        for name in ["Figtree", "GeistMono"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

/// Launcher buttons keep their colour when Spaceleap is not the active app, which is most of the time it is working.
struct LauncherButton: ButtonStyle {
    var isPrimary = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.ui(13.5, .medium))
            .foregroundStyle(isPrimary && isEnabled ? AnyShapeStyle(Theme.onFill) : AnyShapeStyle(.primary))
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

/// The face as a single-colour shape for the menu bar.
@MainActor enum MenuBarIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            let centre = NSPoint(x: 10, y: 9)
            NSColor.black.set()
            NSBezierPath(ovalIn: NSRect(x: centre.x - 5.6, y: centre.y - 5.6, width: 11.2, height: 11.2)).fill()

            let orbit = NSBezierPath(ovalIn: NSRect(x: -9, y: -2.7, width: 18, height: 5.4))
            var turn = AffineTransform(translationByX: centre.x, byY: centre.y)
            turn.rotate(byDegrees: 22)
            orbit.transform(using: turn)
            let context = NSGraphicsContext.current
            context?.saveGraphicsState()
            // The orbit shows only outside the face, so the eyes stay clear at this size.
            let outside = NSBezierPath(rect: NSRect(x: 0, y: 0, width: 20, height: 18))
            outside.append(NSBezierPath(ovalIn: NSRect(x: centre.x - 6.7, y: centre.y - 6.7, width: 13.4, height: 13.4)))
            outside.windingRule = .evenOdd
            outside.addClip()
            orbit.lineWidth = 1.3
            orbit.stroke()
            context?.restoreGraphicsState()

            context?.compositingOperation = .destinationOut
            for x in [-2.1, 2.1] { NSBezierPath(roundedRect: NSRect(x: centre.x + x - 0.85, y: centre.y - 1.5, width: 1.7, height: 3.6), xRadius: 0.85, yRadius: 0.85).fill() }
            return true
        }
        image.isTemplate = true
        return image
    }()
}
