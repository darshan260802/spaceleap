import CoreGraphics

/// A window on the screen, as macOS lists them from front to back.
public struct ScreenWindow: Sendable, Equatable {
    public var id: Int
    public var processID: Int32
    public var layer: Int
    public var frame: CGRect

    public init(id: Int, processID: Int32, layer: Int, frame: CGRect) {
        self.id = id
        self.processID = processID
        self.layer = layer
        self.frame = frame
    }
}

/// Which window a click at a point is meant for, when it is handed to the window instead of being made with the user's pointer.
public enum WindowPick {
    /// `owner` is the app that says it has something at that point. Some apps lay invisible windows over everything, so its own window comes first.
    /// Without one it is the frontmost ordinary window. `own` is Spaceleap itself, which never clicks its own drawings.
    public static func window(at point: CGPoint, owner: Int32?, own: Int32, in windows: [ScreenWindow]) -> ScreenWindow? {
        let there = windows.filter { $0.processID != own && $0.frame.contains(point) }
        if let owner, let window = there.first(where: { $0.processID == owner }) { return window }
        return there.first { $0.layer == 0 }
    }
}
