/// Who listens while a reply is read aloud. Decided in one place, so that no reply is read while nobody could hear the user talk over it.
public enum Ears: Sendable, Equatable {
    /// Nothing, or only what waits for the wake phrase, which can't tell a voice.
    case closed, wakePhrase
    /// Everything that is said, with the learned voice. `isClean` when the sound of the speakers is taken out.
    case open(isClean: Bool)

    public enum Change: Sendable, Equatable { case none, open, cancelEcho }

    /// What has to happen before a reply is heard.
    public func change(mayListen: Bool, isKeyHeld: Bool) -> Change {
        guard mayListen, !isKeyHeld else { return .none }
        return switch self {
        case .closed, .wakePhrase: .open
        case .open(let isClean): isClean ? .none : .cancelEcho
        }
    }

    /// `isLive` when the bar listens as soon as it opens. With neither that nor a wake phrase, the user has chosen a microphone that is off until a key is held.
    public static func mayListen(isMuted: Bool, wakes: Bool, isLive: Bool) -> Bool { !isMuted && (wakes || isLive) }

    /// Whether words count at all. A microphone that is only open for the reply hears the room as well, and that is none of its business.
    /// `isAnswer` when a question is open, and `isCalled` when they hold the wake phrase or a "stop".
    public static func counts(forReplyOnly: Bool, beganOverReply: Bool, isAnswer: Bool, isCalled: Bool) -> Bool { !forReplyOnly || beganOverReply || isAnswer || isCalled }
}
