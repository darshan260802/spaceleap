import Foundation

/// Notices when a task goes in circles: the same steps from the same screen, again and again, with nothing coming of it.
///
/// A click that is carried out isn't progress by itself. When what it should lead to never appears, the model tends to send the very same steps again.
public struct LoopGuard: Sendable {
    public enum Answer: Sendable, Equatable { case goOn, warn, stop }

    private struct Turn: Hashable { var actions: [String]; var screen: Int }

    /// How often the same steps were sent from the same screen, and how often of those they failed.
    private var seen: [Turn: (times: Int, failures: Int)] = [:]
    /// How often the same steps failed, wherever.
    private var failures: [[String]: Int] = [:]
    /// Turns in a row that failed on one screen, whatever was tried.
    private var stuck = (screen: 0, times: 0)

    public init() {}

    /// `actions` are the steps carried out in this turn, `screen` stands for what was on the screen before them, and `hasFailed` when what should come
    /// of them didn't.
    public mutating func turn(_ actions: [String], screen: Int, hasFailed: Bool) -> Answer {
        guard !actions.isEmpty else { return .goOn }
        let turn = Turn(actions: actions, screen: screen)
        var here = seen[turn, default: (0, 0)]
        here.times += 1
        if hasFailed { here.failures += 1 }
        seen[turn] = here
        if hasFailed { failures[actions, default: 0] += 1 }
        stuck = hasFailed ? (screen, stuck.screen == screen ? stuck.times + 1 : 1) : (screen, 0)
        // Whoever looks for something scrolls many times and doesn't find it at first.
        let isScrolling = actions.allSatisfy { $0.hasPrefix("scroll") }, anywhere = hasFailed ? failures[actions, default: 0] : 0
        if here.failures >= 3 || here.times >= 8 || stuck.times >= 5 || anywhere >= (isScrolling ? 15 : 6) { return .stop }
        if here.failures == 2 || here.times == 5 || stuck.times == 4 || anywhere == (isScrolling ? 10 : 4) { return .warn }
        return .goOn
    }
}
