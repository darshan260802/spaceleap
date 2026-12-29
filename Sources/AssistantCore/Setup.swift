/// The screens of the setup, in the order they are shown.
public enum SetupStep: String, CaseIterable, Codable, Sendable {
    case model, talking, hearing, people, handsFree, replies, memory, permissions, opening, habits, control, safety, updates, privacy, done

    /// Copies that can't update themselves have nothing to set up there.
    public static func all(canUpdate: Bool) -> [SetupStep] { allCases.filter { $0 != .updates || canUpdate } }
}

/// Decides when the setup is shown by itself: once on a new Mac, and once after updating from a version that didn't have it.
///
/// Versions up to 1.10.0 saved nothing under this name, so for them it reads as not done yet.
public struct SetupProgress: Codable, Equatable, Sendable {
    /// Finished or skipped. It is never undone, so starting the setup again by hand doesn't bring it back later.
    public private(set) var isOver = false
    /// Where to go on. macOS quits the app after some permissions are given, in the middle of the setup.
    public private(set) var step: SetupStep?

    public init() {}

    /// Reads each value on its own, so a step this version doesn't know never makes a finished setup come back.
    public init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        isOver = (try? saved.decode(Bool.self, forKey: .isOver)) ?? false
        step = try? saved.decode(SetupStep.self, forKey: .step)
    }

    public var isDue: Bool { !isOver }

    /// The screen to begin with, out of those there are.
    public func start(in steps: [SetupStep]) -> SetupStep { step.flatMap { isDue && steps.contains($0) ? $0 : nil } ?? steps.first ?? .model }

    public mutating func reach(_ step: SetupStep) { if isDue { self.step = step } }

    public mutating func end() {
        isOver = true
        step = nil
    }
}
