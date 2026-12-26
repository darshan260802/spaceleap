import CoreGraphics
import Foundation

/// Something on screen the model can refer to by id. Frames are global screen points, top-left origin.
public struct ScreenElement: Sendable, Equatable {
    public enum Source: Sendable { case accessibility, text }

    public var id: String
    public var role: String
    public var label: String
    public var value: String
    public var frame: CGRect
    public var isEnabled: Bool
    public var isFocused: Bool
    public var isSecure: Bool
    public var source: Source
    /// Where a link leads. Used locally to tell results from menus and never sent to the model.
    public var destination: URL?

    public init(id: String, role: String, label: String, value: String = "", frame: CGRect,
                isEnabled: Bool = true, isFocused: Bool = false, isSecure: Bool = false, source: Source = .accessibility) {
        self.id = id
        self.role = role
        self.label = label
        self.value = isSecure ? "" : value
        self.frame = frame
        self.isEnabled = isEnabled
        self.isFocused = isFocused
        self.isSecure = isSecure
        self.source = source
    }

    public var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
    public var isTextInput: Bool { ["field", "textarea", "combobox", "search"].contains(role) }
}

public struct ScreenImage: Sendable {
    public let jpeg: Data
    public let pixelSize: CGSize
    /// The part of the screen this image shows, in global points.
    public let region: CGRect

    public init(jpeg: Data, pixelSize: CGSize, region: CGRect) {
        self.jpeg = jpeg
        self.pixelSize = pixelSize
        self.region = region
    }
}

public enum Site {
    /// The part of an address that identifies a site: its host without "www".
    public static func name(_ url: URL) -> String? {
        guard ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host()?.lowercased() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Reads what a browser's address bar shows, which usually leaves out "https://". Search words give nil.
    public static func address(shown text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if text.contains("://") { return URL(string: text) }
        let host = text.prefix { !"/?#:".contains($0) }
        guard host == "localhost" || (host.contains(".") && host.split(separator: ".").last.map { $0.count >= 2 && $0.allSatisfy(\.isLetter) } == true) else { return nil }
        return URL(string: "https://" + text)
    }
}

public enum CoordinateSpace: String, Codable, Sendable, CaseIterable {
    case pixels
    case grid1000
}

public struct Snapshot: Sendable {
    public var appName: String
    public var bundleID: String
    public var processID: Int32
    public var windowTitle: String
    public var defaultButton: String
    public var elements: [ScreenElement]
    public var overview: ScreenImage?
    public var details: [ScreenImage]
    /// The web page in front, when a browser is.
    public var page: URL?
    /// Other open windows, as "App: title", and running apps without a visible window.
    public var otherWindows: [String] = []
    public var otherApps: [String] = []

    /// Whether the elements alone describe the window well enough to work without a picture.
    public var isWellDescribed: Bool {
        let controls = elements.filter { ["button", "link", "tab", "checkbox", "switch", "radio", "popup", "field", "search", "textarea", "menuitem"].contains($0.role) }
        let named = controls.count { !$0.label.isEmpty }
        // A browser that hasn't shared its page yet looks like a toolbar with nothing underneath.
        return named >= 15 && named * 10 >= controls.count * 8 && (page == nil || elements.contains { ["link", "heading"].contains($0.role) })
            && !elements.contains { $0.source == .text }
    }

    public var site: String? { page.flatMap(Site.name) }

    public init(appName: String, bundleID: String, processID: Int32 = 0, windowTitle: String = "", defaultButton: String = "",
                elements: [ScreenElement] = [], overview: ScreenImage? = nil, details: [ScreenImage] = []) {
        self.appName = appName
        self.bundleID = bundleID
        self.processID = processID
        self.windowTitle = windowTitle
        self.defaultButton = defaultButton
        self.elements = elements
        self.overview = overview
        self.details = details
    }

    public func element(_ id: String) -> ScreenElement? { elements.first { $0.id == id } }
    public var focused: ScreenElement? { elements.first(where: \.isFocused) }

    /// Smallest element under a point, which is the one a click there would hit.
    public func element(at point: CGPoint) -> ScreenElement? {
        elements.filter { $0.frame.contains(point) }.min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    public func screenPoint(fromModel point: CGPoint, space: CoordinateSpace) -> CGPoint? {
        guard let overview else { return nil }
        let extent = space == .grid1000 ? CGSize(width: 1000, height: 1000) : overview.pixelSize
        guard point.x >= 0, point.y >= 0, point.x <= extent.width, point.y <= extent.height else { return nil }
        return CGPoint(x: overview.region.minX + point.x / extent.width * overview.region.width,
                       y: overview.region.minY + point.y / extent.height * overview.region.height)
    }

    public func modelPoint(fromScreen point: CGPoint, space: CoordinateSpace) -> CGPoint? {
        guard let overview, overview.region.contains(point) else { return nil }
        let extent = space == .grid1000 ? CGSize(width: 1000, height: 1000) : overview.pixelSize
        return CGPoint(x: ((point.x - overview.region.minX) / overview.region.width * extent.width).rounded(),
                       y: ((point.y - overview.region.minY) / overview.region.height * extent.height).rounded())
    }
}

public enum ImageSizer {
    static let maxEdge: CGFloat = 1568
    static let maxTiles: CGFloat = 1568
    static let tile: CGFloat = 28

    /// Largest size no provider in use has to shrink again, so model coordinates map straight back to the screen.
    public static func fit(_ size: CGSize, maxWidth: Int) -> CGSize {
        guard size.width > 0, size.height > 0 else { return size }
        let limit = min(CGFloat(maxWidth), size.width, maxEdge, maxEdge * size.width / size.height)
        var width = limit.rounded(.down)
        while width > tile {
            let height = max(1, (width * size.height / size.width).rounded())
            if (width / tile).rounded(.up) * (height / tile).rounded(.up) <= maxTiles { return CGSize(width: width, height: height) }
            width -= 4
        }
        return CGSize(width: width, height: max(1, (width * size.height / size.width).rounded()))
    }
}
