/// The app's name, used everywhere it is shown or spoken. When changing it, also change `Resources/Info.plist`.
public enum Brand {
    public static let name = "Spaceleap"
    static let spoken = name.lowercased()

    /// The recogniser usually hears the name as two words.
    static func joined(_ text: String) -> String { text.replacingOccurrences(of: "space leap", with: spoken) }
}
