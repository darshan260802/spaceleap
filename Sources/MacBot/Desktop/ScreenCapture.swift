import CoreImage
import CoreMedia
import MacBotCore
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

/// A frame of one display. The buffer is only read after capture, so sharing it is safe.
struct ScreenFrame: @unchecked Sendable {
    let buffer: CVPixelBuffer
    /// Display bounds in global points.
    let region: CGRect
}

/// Keeps the newest frame of one display warm in memory. macOS sends a frame only when something changes,
/// which doubles as the signal that the screen has settled.
final class ScreenCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "app.macbot.capture", qos: .userInteractive)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var stream: SCStream?
    private var displayID: CGDirectDisplayID?
    private var region = CGRect.zero
    private var latest: CVPixelBuffer?
    private var lastChange = ContinuousClock.now

    func start(containing point: CGPoint?) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let display = content.displays.first { point.map($0.frame.contains) ?? false } ?? content.displays.first
        guard let display else { throw CommandError("no display is available") }
        if lock.withLock({ stream != nil && displayID == display.displayID && region == display.frame }) { return }
        await stop()

        let ownApp = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: [])
        let settings = SCStreamConfiguration()
        settings.width = Int(filter.contentRect.width * CGFloat(filter.pointPixelScale))
        settings.height = Int(filter.contentRect.height * CGFloat(filter.pointPixelScale))
        settings.pixelFormat = kCVPixelFormatType_32BGRA
        settings.colorSpaceName = CGColorSpace.sRGB
        settings.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        settings.queueDepth = 3
        settings.showsCursor = false

        let stream = SCStream(filter: filter, configuration: settings, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        lock.withLock {
            self.stream = stream
            displayID = display.displayID
            region = display.frame
            latest = nil
        }
        do { try await stream.startCapture() }
        catch {
            lock.withLock { self.stream = nil }
            throw error
        }
    }

    func stop() async {
        let old = lock.withLock {
            defer { stream = nil; latest = nil; displayID = nil }
            return stream
        }
        try? await old?.stopCapture()
    }

    func frame() async throws -> ScreenFrame {
        for _ in 0..<200 {
            if let frame = lock.withLock({ latest.map { ScreenFrame(buffer: $0, region: region) } }) { return frame }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CommandError("the screen could not be captured")
    }

    /// Returns once nothing has changed for a moment, or after the limit for screens that never rest.
    func settle(quiet: Duration = .milliseconds(80), limit: Duration = .milliseconds(800)) async throws {
        let start = ContinuousClock.now
        while true {
            let now = ContinuousClock.now
            let rested = lock.withLock { lastChange.duration(to: now) }
            if rested >= quiet || start.duration(to: now) >= limit { return }
            try await Task.sleep(for: min(quiet - rested, .milliseconds(20)))
        }
    }

    // MARK: Images

    func overview(_ frame: ScreenFrame, maxWidth: Int) throws -> ScreenImage {
        try encode(frame, area: frame.region, maxWidth: maxWidth, quality: 0.6)
    }

    func closeUp(_ frame: ScreenFrame, area: CGRect) throws -> ScreenImage {
        try encode(frame, area: area, maxWidth: 1280, quality: 0.8)
    }

    func crop(_ frame: ScreenFrame, area: CGRect) -> CGImage? {
        let (image, _) = cropped(frame, area: area)
        return context.createCGImage(image, from: image.extent)
    }

    private func encode(_ frame: ScreenFrame, area: CGRect, maxWidth: Int, quality: Double) throws -> ScreenImage {
        let (image, region) = cropped(frame, area: area)
        let size = ImageSizer.fit(image.extent.size, maxWidth: maxWidth)
        let scaled = image
            .transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
            .transformed(by: CGAffineTransform(scaleX: size.width / image.extent.width, y: size.height / image.extent.height), highQualityDownsample: true)
            .cropped(to: CGRect(origin: .zero, size: size))
        let options = [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality]
        guard let data = context.jpegRepresentation(of: scaled, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, options: options) else {
            throw CommandError("the screen image could not be prepared")
        }
        return ScreenImage(jpeg: data, pixelSize: size, region: region)
    }

    /// Core Image counts from the bottom left, the screen from the top left.
    private func cropped(_ frame: ScreenFrame, area: CGRect) -> (CIImage, CGRect) {
        let image = CIImage(cvPixelBuffer: frame.buffer)
        let region = area.intersection(frame.region)
        guard !region.isEmpty else { return (image, frame.region) }
        let scale = image.extent.width / frame.region.width
        let pixels = CGRect(x: (region.minX - frame.region.minX) * scale,
                            y: image.extent.height - (region.maxY - frame.region.minY) * scale,
                            width: region.width * scale, height: region.height * scale).integral.intersection(image.extent)
        return (image.cropped(to: pixels), region)
    }

    // MARK: Stream

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let buffer = sample.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        lock.withLock {
            guard stream === self.stream else { return }
            latest = buffer
            lastChange = .now
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        lock.withLock {
            guard stream === self.stream else { return }
            self.stream = nil
            latest = nil
            displayID = nil
        }
    }
}
