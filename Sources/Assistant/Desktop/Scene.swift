import AppKit
@preconcurrency import ApplicationServices
import AssistantCore
import Vision

/// Everything that can be seen, not only the app in front.
enum Scene {
    /// Visible windows from front to back, without our own.
    static func layers() -> [Layer] {
        let own = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        return list.compactMap { window in
            guard let id = window[kCGWindowNumber] as? UInt32, let owner = window[kCGWindowOwnerPID] as? Int32, owner != own, let level = window[kCGWindowLayer] as? Int,
                  let bounds = window[kCGWindowBounds] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds), window[kCGWindowAlpha] as? Double ?? 1 > 0.05 else { return nil }
            let layer = Layer(id: id, owner: owner, name: window[kCGWindowOwnerName] as? String ?? "", level: level, frame: frame)
            return Layers.isWindow(layer) ? layer : nil
        }
    }

    static func layer(of window: AXNode?, in layers: [Layer]) -> Layer? {
        guard let window, let frame = AccessibilityReader.frame(of: window) else { return nil }
        let owner = window.processID
        return layers.first { $0.owner == owner && abs($0.frame.minX - frame.minX) < 4 && abs($0.frame.minY - frame.minY) < 4 && abs($0.frame.width - frame.width) < 6 && abs($0.frame.height - frame.height) < 6 }
    }

    /// The visible contents of another app's window. A few quick looks matter more than one complete one.
    static func read(_ layer: Layer, in layers: [Layer], limit: Int) -> [AXItem] {
        let app = AXNode(ref: AXUIElementCreateApplication(layer.owner))
        AXUIElementSetMessagingTimeout(app.ref, 0.15)
        // System messages often have no window list, but their window is among the children.
        let windows = app.nodes(kAXWindowsAttribute) + app.nodes(kAXChildrenAttribute)
        guard let window = windows.first(where: { self.layer(of: $0, in: [layer]) != nil }) else { return [] }
        return AccessibilityReader.contents(of: window, clip: layer.frame, limit: limit, for: .milliseconds(90)).compactMap { item in
            guard !Layers.hides(item.element.frame, of: layer.id, in: layers) else { return nil }
            var item = item
            item.element.place = layer.name
            item.element.owner = layer.owner
            return item
        }
    }

    /// Icons on the desktop that no window covers.
    static func desktopIcons(in layers: [Layer], on screen: CGRect) -> [AXItem] {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return [] }
        let app = AXNode(ref: AXUIElementCreateApplication(finder.processIdentifier))
        AXUIElementSetMessagingTimeout(app.ref, 0.15)
        guard let desktop = app.nodes(kAXChildrenAttribute).first(where: { $0.string(kAXRoleAttribute) == kAXScrollAreaRole }) else { return [] }
        return AccessibilityReader.contents(of: desktop, clip: screen, limit: 80, for: .milliseconds(90)).compactMap { item in
            guard !item.element.label.isEmpty, !Layers.hides(item.element.frame, of: nil, in: layers) else { return nil }
            var item = item
            if item.element.role == "image" { item.element.role = "icon" }
            item.element.place = "Desktop"
            item.element.owner = finder.processIdentifier
            return item
        }
    }

    /// What macOS recognises by looking: faces, people, cats and dogs, and codes. Their outlines are exact.
    static func recognise(_ image: CGImage, region: CGRect) -> [ScreenElement] {
        let faces = VNDetectFaceRectanglesRequest(), people = VNDetectHumanRectanglesRequest(), animals = VNRecognizeAnimalsRequest(), codes = VNDetectBarcodesRequest()
        people.upperBodyOnly = false
        try? VNImageRequestHandler(cgImage: image).perform([faces, people, animals, codes])
        func element(_ box: CGRect, _ label: String) -> ScreenElement {
            ScreenElement(id: "", role: "picture", label: label, frame: CGRect(x: region.minX + box.minX * region.width, y: region.minY + (1 - box.maxY) * region.height,
                                                                              width: box.width * region.width, height: box.height * region.height), source: .text)
        }
        return (faces.results ?? []).filter { $0.confidence > 0.5 }.map { element($0.boundingBox, "human face") }
            + (people.results ?? []).filter { $0.confidence > 0.6 }.map { element($0.boundingBox, "person") }
            + (animals.results ?? []).filter { $0.confidence > 0.6 }.map { element($0.boundingBox, $0.labels.first?.identifier.lowercased() ?? "animal") }
            + (codes.results ?? []).map { element($0.boundingBox, $0.symbology == .qr ? "QR code" : "barcode") }
    }
}
