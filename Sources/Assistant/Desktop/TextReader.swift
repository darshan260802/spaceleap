import CoreGraphics
import AssistantCore
import os
import Vision

/// On-device text recognition, used where an app gives no readable labels.
enum TextReader {
    /// False until macOS has prepared the recogniser, which can take half a minute the first time a new version runs.
    static var isReady: Bool { ready.withLock { $0 } }
    private static let ready = OSAllocatedUnfairLock(initialState: false)

    /// `region` is the part of the screen the image shows, in global points.
    static func read(_ image: CGImage, region: CGRect) -> [ScreenElement] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { result in
            guard let text = result.topCandidates(1).first, text.confidence > 0.3 else { return nil }
            let box = result.boundingBox
            let frame = CGRect(x: region.minX + box.minX * region.width, y: region.minY + (1 - box.maxY) * region.height,
                               width: box.width * region.width, height: box.height * region.height)
            return ScreenElement(id: "", role: "text", label: text.string, frame: frame, source: .text)
        }
    }

    /// The first recognition after installation can take many seconds, so it happens before the user needs it.
    static func warmUp() {
        let context = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let image = context?.makeImage() else { return }
        let area = CGRect(x: 0, y: 0, width: 64, height: 32)
        _ = read(image, region: area)
        _ = Scene.recognise(image, region: area)
        ready.withLock { $0 = true }
    }
}
