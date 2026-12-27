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
    /// The window or app it is in, when that isn't the one in front.
    public var place = ""
    /// Whose element it is, when that isn't the app in front.
    public var owner: Int32?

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

    /// Something found by its outline alone, which has a number but no name.
    public static let markRole = "unnamed"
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
    case fraction

    /// The number that stands for the right and bottom edge.
    public func extent(of size: CGSize) -> CGSize {
        switch self {
        case .pixels: size
        case .grid1000: CGSize(width: 1000, height: 1000)
        case .fraction: CGSize(width: 1, height: 1)
        }
    }

    public func words(for size: CGSize) -> String {
        switch self {
        case .pixels: "pixels of the image, which is \(Int(size.width)) wide and \(Int(size.height)) high"
        case .grid1000: "a 0-1000 grid over the image, in both directions"
        case .fraction: "fractions of the image from 0 to 1 with three decimals, in both directions"
        }
    }

    /// Some models answer in fractions whatever they are asked for. A place such as 0.82,0.01 can't be anything else.
    func used(for point: CGPoint) -> CoordinateSpace {
        point.x <= 1 && point.y <= 1 && (point.x != point.x.rounded() || point.y != point.y.rounded()) ? .fraction : self
    }

    func round(_ value: CGFloat) -> CGFloat { self == .fraction ? (value * 1000).rounded() / 1000 : value.rounded() }
    func text(_ point: CGPoint) -> String { self == .fraction ? String(format: "%.3f,%.3f", point.x, point.y) : "\(Int(point.x)),\(Int(point.y))" }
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
    /// Another app's window, such as a system message, covers part of the one in front.
    public var isCovered = false
    public var drawings: [Drawing] = []
    /// The whole screen this was read from, in global points.
    public var display = CGRect.zero
    /// What macOS itself says about the Mac now, such as the time and the battery.
    public var facts = ""

    /// Whether the elements alone describe the window well enough to work without a picture.
    public var isWellDescribed: Bool {
        let controls = elements.filter { ["button", "link", "tab", "checkbox", "switch", "radio", "popup", "field", "search", "textarea", "menuitem"].contains($0.role) }
        let named = controls.count { !$0.label.isEmpty }
        // A browser that hasn't shared its page yet looks like a toolbar with nothing underneath.
        return !isCovered && named >= 15 && named * 10 >= controls.count * 8 && (page == nil || elements.contains { ["link", "heading"].contains($0.role) })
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
        display = overview?.region ?? .zero
    }

    public func element(_ id: String) -> ScreenElement? { elements.first { $0.id == id } }
    public var focused: ScreenElement? { elements.first(where: \.isFocused) }

    /// Smallest element under a point, which is the one a click there would hit.
    public func element(at point: CGPoint) -> ScreenElement? {
        elements.filter { $0.frame.contains(point) }.min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    public func screenPoint(fromModel point: CGPoint, space: CoordinateSpace) -> CGPoint? {
        guard let overview else { return nil }
        let extent = space.used(for: point).extent(of: overview.pixelSize)
        guard point.x >= 0, point.y >= 0, point.x <= extent.width, point.y <= extent.height else { return nil }
        return CGPoint(x: overview.region.minX + point.x / extent.width * overview.region.width,
                       y: overview.region.minY + point.y / extent.height * overview.region.height)
    }

    /// From a position in the close-up image to the screen.
    public func screenPoint(inCloseUp point: CGPoint, space: CoordinateSpace) -> CGPoint? {
        guard let image = details.first else { return nil }
        let extent = space.used(for: point).extent(of: image.pixelSize)
        guard point.x >= 0, point.y >= 0, point.x <= extent.width, point.y <= extent.height else { return nil }
        return CGPoint(x: image.region.minX + point.x / extent.width * image.region.width, y: image.region.minY + point.y / extent.height * image.region.height)
    }

    public func modelPoint(fromScreen point: CGPoint, space: CoordinateSpace) -> CGPoint? {
        guard let overview, overview.region.contains(point) else { return nil }
        let extent = space.extent(of: overview.pixelSize)
        return CGPoint(x: space.round((point.x - overview.region.minX) / overview.region.width * extent.width),
                       y: space.round((point.y - overview.region.minY) / overview.region.height * extent.height))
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
