import CoreGraphics

/// One window on the screen. Lists are ordered from front to back.
public struct Layer: Sendable, Equatable {
    public var id: UInt32
    public var owner: Int32
    public var name: String
    public var level: Int
    public var frame: CGRect

    public init(id: UInt32, owner: Int32, name: String, level: Int, frame: CGRect) {
        self.id = id
        self.owner = owner
        self.name = name
        self.level = level
        self.frame = frame
    }
}

public enum Layers {
    /// Windows a person would call windows: ordinary ones, floating panels and system messages, but not the Dock or menu bar.
    public static func isWindow(_ layer: Layer) -> Bool { (0..<20).contains(layer.level) && layer.frame.width >= 60 && layer.frame.height >= 40 }

    /// The window seen at a point.
    public static func top(at point: CGPoint, in layers: [Layer]) -> Layer? { layers.first { $0.frame.contains(point) } }

    /// Whether anything in front of a window hides the middle of `rect`.
    public static func hides(_ rect: CGRect, of window: UInt32?, in layers: [Layer]) -> Bool {
        let middle = CGPoint(x: rect.midX, y: rect.midY)
        for layer in layers {
            if layer.id == window { return false }
            if layer.frame.contains(middle) { return true }
        }
        return false
    }

    /// Other apps' windows that cover part of the front app's window. A system message is the usual one.
    public static func covering(_ window: UInt32?, frame: CGRect, owner: Int32, in layers: [Layer]) -> [Layer] {
        let above = window.flatMap { id in layers.firstIndex { $0.id == id } }.map { layers[..<$0] } ?? layers.prefix { $0.owner != owner }
        return above.filter { $0.owner != owner && $0.frame.intersects(frame) }
    }
}
