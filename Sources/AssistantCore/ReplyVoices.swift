import Foundation

/// A voice of the downloaded speech model, Phonon. Gender and age are how its maker, Gradium, describes the voice.
/// They tell how it sounds and are nobody's real age.
public struct ReplyVoice: Sendable, Equatable, Identifiable {
    public enum Gender: String, Codable, Sendable, CaseIterable { case female, male }
    public enum Age: String, Sendable, CaseIterable { case young, adult, middle }
    public enum Accent: String, Sendable { case american = "us", british = "gb" }

    public let name: String
    public let gender: Gender
    public let age: Age
    public let accent: Accent
    /// What the model calls it.
    public var id: String { "en_\(accent.rawValue)_\(name)" }

    private init(_ name: String, _ gender: Gender, _ age: Age, _ accent: Accent) {
        self.name = name
        self.gender = gender
        self.age = age
        self.accent = accent
    }

    /// The catalogue's "Young" and "Young Adult" are one group here. The first of a group is what choosing the group picks.
    public static let all: [ReplyVoice] = [
        .init("Marlowe", .female, .young, .american), .init("Juniper", .female, .young, .american), .init("Brooklyn", .female, .young, .american),
        .init("Lottie", .female, .young, .british),
        .init("Freya", .female, .young, .british), .init("Elodie-Rose", .female, .young, .british),
        .init("Miles", .male, .young, .american), .init("Easton", .male, .young, .american), .init("Micah", .male, .young, .american),
        .init("Alfie", .male, .young, .british), .init("Teddy", .male, .young, .british),
        .init("Harper", .female, .adult, .american), .init("Zoey", .female, .adult, .american), .init("Maeve", .female, .adult, .british),
        .init("Pippa", .female, .adult, .british), .init("Imogen", .female, .adult, .british),
        .init("Russell", .male, .adult, .american), .init("Toby", .male, .adult, .british),
        .init("Everly", .female, .middle, .american), .init("Hadley", .female, .middle, .american), .init("Delia", .female, .middle, .american),
        .init("Bryony", .female, .middle, .british),
        .init("Trevor", .male, .middle, .american), .init("Preston", .male, .middle, .american), .init("Hugh", .male, .middle, .british),
        .init("Edwin", .male, .middle, .british), .init("Spencer", .male, .middle, .british),
    ]

    public static func group(_ gender: Gender, _ age: Age) -> [ReplyVoice] { all.filter { $0.gender == gender && $0.age == age } }
}

/// A voice for a language other than English, by language and gender. This is how the helper is told which one to use.
public struct SpokenVoice: Sendable, Equatable {
    public let language: String, gender: ReplyVoice.Gender
    public var id: String { "\(language):\(gender.rawValue)" }

    public init(_ language: String, _ gender: ReplyVoice.Gender) { (self.language, self.gender) = (language, gender) }

    /// The same for the best voices: language, name and how glad to sound, from -1 to 1.
    public func expressive(_ mood: Mood) -> String { "\(language):\(gender == .male ? "Arjun" : "Ananya"):\(mood == .happy ? 1 : mood == .sad ? -1 : 0)" }

    public init(id: String) {
        let parts = id.split(separator: ":").map(String.init)
        self.init(parts.first ?? "", parts.last.flatMap(ReplyVoice.Gender.init) ?? .female)
    }
}

/// How replies are read aloud.
public struct ReplySpeech: Codable, Sendable, Equatable {
    public enum Engine: String, Codable, Sendable { case natural, apple }

    /// `natural` needs a download. Until it is there, Apple's voice speaks.
    public var engine = Engine.natural
    public var voiceID = ReplyVoice.all[0].id
    /// 1 is the pace the voice speaks at by itself.
    public var speed = 1.0 { didSet { speed = Self.allowed(speed) } }

    public static let speeds = 0.8...1.3

    public init() {}

    public init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        engine = (try? saved.decode(Engine.self, forKey: .engine)) ?? .natural
        voiceID = (try? saved.decode(String.self, forKey: .voiceID)) ?? ReplyVoice.all[0].id
        speed = Self.allowed((try? saved.decode(Double.self, forKey: .speed)) ?? 1)
    }

    /// A voice that is no longer offered becomes the first one.
    public var voice: ReplyVoice { ReplyVoice.all.first { $0.id == voiceID } ?? ReplyVoice.all[0] }

    /// Gender and age are read from the voice, so the three choices can never contradict each other.
    public var gender: ReplyVoice.Gender {
        get { voice.gender }
        set { if newValue != gender { pick(newValue, age) } }
    }
    public var age: ReplyVoice.Age {
        get { voice.age }
        set { if newValue != age { pick(gender, newValue) } }
    }

    private mutating func pick(_ gender: ReplyVoice.Gender, _ age: ReplyVoice.Age) {
        let group = ReplyVoice.group(gender, age)
        voiceID = (group.first { $0.accent == voice.accent } ?? group[0]).id
    }

    private static func allowed(_ speed: Double) -> Double { speed.isFinite ? min(max(speed, speeds.lowerBound), speeds.upperBound) : 1 }
}
