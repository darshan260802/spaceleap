import AssistantCore
import CoreGraphics
import Foundation
import Observation

/// Draws the same requests in the earlier way and the new one with the user's own model, so the choice rests on what it really does.
@MainActor @Observable final class DrawingComparison {
    struct Attempt { var picture: Artwork?, note = "", seconds = 0.0, issues = 0 }
    struct Row: Identifiable { let id: String; var before: Attempt?, after: Attempt? }

    /// Deliberately unlike each other, and none of them is mentioned in what the model is told.
    nonisolated static let requests = [
        "Draw a rectangle", "Draw a piano", "Draw a diagonal line from the top left to the bottom right of the screen", "Draw a clock showing ten past ten", "Draw a cat",
        "Draw a house with a garden", "Draw a weekly calendar with the days", "Draw a bicycle", "Divide the screen into three equal columns", "Draw a bar chart of 4, 8, 15, 16 and 23 with labels",
        "Draw the solar system", "Draw a flowchart for making tea", "Draw a chess board with the pieces at the start", "Draw a heart with an arrow through it", "Draw a guitar",
        "Draw a cross in the middle of the screen", "Draw a snowflake", "Draw a floor plan of a two bedroom flat", "Draw a smiling face", "Draw the water cycle with labels",
    ]

    private(set) var rows: [Row] = []
    private(set) var isRunning = false
    private(set) var modelName = ""
    private(set) var error: String?
    @ObservationIgnored private var run: Task<Void, Never>?

    func start(_ config: ProviderConfig, name: String, quick: Thinking?, secret: @escaping @Sendable () async throws -> String) {
        stop()
        isRunning = true
        error = nil
        modelName = name
        rows = Self.requests.map { Row(id: $0) }
        let client = HTTPModelClient(config: config, quick: quick, secret: secret)
        run = Task {
            await withTaskGroup(of: (Int, Bool, Attempt).self) { group in
                var jobs = rows.indices.flatMap { [($0, false), ($0, true)] }[...]
                func next() {
                    guard let (index, isNew) = jobs.popFirst() else { return }
                    let request = Self.requests[index]
                    group.addTask { (index, isNew, await Self.attempt(request, isNew: isNew, client)) }
                }
                for _ in 0..<4 { next() }
                for await (index, isNew, attempt) in group {
                    guard !Task.isCancelled else { group.cancelAll(); return }
                    if isNew { rows[index].after = attempt } else { rows[index].before = attempt }
                    next()
                }
            }
            if !Task.isCancelled { isRunning = false }
        }
    }

    func stop() {
        run?.cancel()
        run = nil
        isRunning = false
    }

    /// "18 of 20 drawn, 2 measured problems, 6 s each"
    func summary(isNew: Bool) -> String {
        let done = rows.compactMap { isNew ? $0.after : $0.before }
        guard !done.isEmpty else { return "" }
        let issues = done.reduce(0) { $0 + $1.issues }
        let seconds = done.map(\.seconds).sorted()[done.count / 2]
        return "\(done.count { $0.picture != nil }) of \(done.count) drawn, \(issues) measured \(issues == 1 ? "problem" : "problems"), about \(String(format: "%.0f", seconds)) s each"
    }

    private nonisolated static func attempt(_ request: String, isNew: Bool, _ client: HTTPModelClient) async -> Attempt {
        let start = ContinuousClock.now
        var attempt = Attempt()
        do {
            attempt.picture = isNew ? try await Sketch.draw(request, screen: CGSize(width: 1600, height: 960), model: client, run: DrawingProcess.run) : try await EarlierDrawing.draw(request, model: client)
            if let picture = attempt.picture { attempt.issues = Sketch.issues(in: picture).count } else { attempt.note = "No drawing" }
        } catch { attempt.note = (error as? CommandError)?.description ?? error.localizedDescription }
        attempt.seconds = start.duration(to: .now) / .seconds(1)
        return attempt
    }
}

/// How pictures were drawn before: the model wrote every position itself, as SVG. Only kept for the comparison.
enum EarlierDrawing {
    static func draw(_ request: String, model: any ModelClient) async throws -> Artwork? {
        let instructions = """
        You draw pictures as SVG. Reply with one SVG and nothing else: no explanation and no code fences.

        Start with <svg viewBox="0 0 1000 600"> and end with </svg>.
        - The drawing appears on a nearly black background. Give dark parts a light outline, or put them on something lighter.
        - Use only rect, circle, ellipse, line, polyline, polygon, path, text and g. No gradients, filters, images, styles, scripts or animation.
        - Write a fill or stroke on every shape, as a hex colour. Use fill="none" for outlines.
        - Shapes appear in the order you write them, so begin with the large ones at the back.
        - Fill most of the canvas, centred, at least 30 from every edge.
        - Draw it so anyone recognises it at once. Work out sizes and spacing exactly, so repeated parts are even and edges meet.
        - Use 10 to 80 shapes. Prefer simple, clean shapes over long paths.
        - Draw exactly what was asked for. Requests are usually spoken, so allow for small recognition mistakes.
        """
        var text = ""
        for try await more in model.stream(ModelRequest(instructions: instructions, text: "REQUEST\n" + request)) { text += more }
        return Sketch.picture(fromSVG: text)
    }
}
