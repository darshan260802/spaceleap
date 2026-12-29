/// What the user would lose if the app restarted now. That the bar is open, shows a result or listens to silence is not part of it.
public struct Activity: Sendable, Equatable {
    public var isWorking: Bool
    public var isTalking: Bool
    public var hasDraft: Bool

    public init(isWorking: Bool = false, isTalking: Bool = false, hasDraft: Bool = false) {
        self.isWorking = isWorking
        self.isTalking = isTalking
        self.hasDraft = hasDraft
    }

    var isNothing: Bool { self == Activity() }
}

/// How long a new version waits for what is going on.
public enum UpdateWait {
    /// What a running task gets to finish when the user asked for the update.
    public static let grace = Duration.seconds(60)
    /// How long an update nobody asked for waits before it asks.
    public static let patience = Duration.seconds(3600)

    /// Who presses Install wants the restart, so only a running task may delay it, and not for long. One that comes by itself waits its turn.
    public static func mayRestart(_ activity: Activity, byHand: Bool, waited: Duration) -> Bool {
        byHand ? !activity.isWorking || waited >= grace : activity.isNothing
    }

    public static func shouldAsk(byHand: Bool, waited: Duration) -> Bool { !byHand && waited >= patience }
}
