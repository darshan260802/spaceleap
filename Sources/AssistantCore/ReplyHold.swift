import Foundation

/// Tells somebody close to the microphone from everything behind them: a crowd, a television, people at the next table.
///
/// How loud a room is differs from place to place, so nothing is loud by itself. Speech counts only when it clearly rises above what the last
/// seconds sounded like, and talk that never stops becomes part of that.
public struct Foreground: Sendable {
    /// Decibels above the background.
    private static let rise = 5.0
    /// Fainter than this is far away, however silent the room.
    private static let faintest = -52.0
    /// Seconds between two words of one speaker.
    private static let gap = 0.3

    private var background = -60.0
    /// Seconds since the last of it.
    public private(set) var quiet = 0.0
    /// Seconds of close speech since the last real gap.
    public private(set) var voiced = 0.0

    public init() {}

    /// `level` is the loudness from 0 to 1. True when this moment is close speech.
    public mutating func hear(level: Double, isSpeech: Bool, seconds: Double) -> Bool {
        let decibels = 20 * log10(max(level, 0.00001)), isLoud = decibels > max(background + Self.rise, Self.faintest), isClose = isSpeech && isLoud
        // The background follows a voice only slowly, or the first word would hide the second.
        background += (decibels - background) * min(1, seconds * (isClose ? 0.3 : 2.5))
        if isClose {
            voiced += seconds
            quiet = 0
        } else {
            quiet += seconds
            if quiet >= Self.gap { voiced = 0 }
        }
        return isClose
    }
}

/// Decides from the first moments of a voice whether it is the user's, a tenth of a second at a time.
///
/// Measured with 11 real speakers on one microphone. In a quiet room the user was known every time, half of the time within 0.53 s, and at the worst, as
/// loud and as close as the user, another man was taken for them 17 times in 100. More of the voice takes such a mistake back.
public struct EarlyVoice: Sendable {
    public enum Answer: Sendable, Equatable { case undecided, user, other }

    /// Seconds of close speech before the first look, and between two.
    public static let first = 0.25
    public static let step = 0.1

    private var fair = 0
    private var answer = Answer.undecided
    public var isUser: Bool { answer == .user }

    public init() {}

    /// The word is over. A short one, such as "ruko", never gives more to judge by.
    public mutating func ended(likeness: Double, limit: Double, seconds: Double) -> Answer {
        if answer == .undecided, seconds <= 0.55, likeness - limit >= 0.08 { answer = .user }
        return answer
    }

    public mutating func look(likeness: Double, limit: Double, seconds: Double) -> Answer {
        let margin = likeness - limit
        switch answer {
        case .undecided:
            fair = margin >= 0.06 && seconds >= 0.4 ? fair + 1 : 0
            if margin >= 0.14 || fair >= 2 { answer = .user }
        case .user: if seconds >= 1.2, margin < -VoicePieces.margin { answer = .other }
        case .other: break
        }
        return answer
    }
}

/// Keeps a reply silent while the user talks over it, until it is known whether they were talking to Spaceleap.
public struct ReplyHold: Sendable {
    public enum Step: Sendable, Equatable {
        case none, pause
        /// Go on exactly where it went silent.
        case resume
        /// What was left of the reply isn't wanted any more.
        case drop
    }

    /// Seconds without the user's voice and without an open question after which it goes on by itself.
    public static let patience = 3.0
    /// However long an answer takes, it isn't silent for longer than this after the user's last sound.
    public static let longest = 10.0
    /// The user is still in the middle of a sentence this long after the last sound of their voice.
    private static let breath = 1.0

    public private(set) var isPaused = false
    private var questions = 0
    private var last = 0.0

    public init() {}

    public mutating func heardUser(at time: Double) -> Step {
        last = time
        guard !isPaused else { return .none }
        isPaused = true
        return .pause
    }

    /// The model was asked whether the words were meant for it.
    public mutating func asked() { questions += 1 }

    public mutating func answered(isMeant: Bool, at time: Double) -> Step {
        questions = max(0, questions - 1)
        guard isPaused else { return isMeant ? .drop : .none }
        if isMeant { return end(.drop) }
        return questions == 0 && time - last >= Self.breath ? end(.resume) : .none
    }

    /// The phrase held nothing for it: another voice, noise, or words that ask for nothing.
    public mutating func wasNothing(at time: Double) -> Step { isPaused && questions == 0 ? end(.resume) : .none }

    /// It may be the beginning of something.
    public mutating func expectsMore(at time: Double) { last = max(last, time) }

    /// Called now and then while it is paused.
    public mutating func passed(at time: Double) -> Step { isPaused && time - last >= (questions == 0 ? Self.patience : Self.longest) ? end(.resume) : .none }

    private mutating func end(_ step: Step) -> Step {
        self = ReplyHold()
        return step
    }
}
