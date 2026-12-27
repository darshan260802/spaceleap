import Foundation

/// A version such as 1.10.2. Compared by its numbers, so 1.10 is newer than 1.9.
public struct Version: Comparable, Sendable, CustomStringConvertible {
    private let parts: [Int]

    public init?(_ text: String) {
        let text = text.hasPrefix("v") ? String(text.dropFirst()) : text, parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...4).contains(parts.count), !parts.contains(nil), !parts.contains(where: { $0! < 0 }) else { return nil }
        self.parts = parts.compactMap { $0 }
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }
    private var padded: [Int] { parts + Array(repeating: 0, count: 4 - parts.count) }
    public static func == (a: Version, b: Version) -> Bool { a.padded == b.padded }
    public static func < (a: Version, b: Version) -> Bool { a.padded.lexicographicallyPrecedes(b.padded) }
}

/// The newest release, as GitHub describes it.
public struct Release: Sendable, Equatable {
    public var version: Version
    public var notes: String
    public var page: URL
    public var download: URL
    public var bytes: Int64
    public var sha256: String

    /// Nil when it isn't something to install: a draft, a test version, or without a disk image and its checksum.
    public init?(json data: Data) {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], json["draft"] as? Bool != true, json["prerelease"] as? Bool != true,
              let tag = json["tag_name"] as? String, let version = Version(tag), let page = (json["html_url"] as? String).flatMap(URL.init(string:)),
              let file = (json["assets"] as? [[String: Any]])?.first(where: { ($0["name"] as? String)?.hasSuffix(".dmg") == true }),
              let download = (file["browser_download_url"] as? String).flatMap(URL.init(string:)), let bytes = (file["size"] as? NSNumber)?.int64Value,
              let digest = file["digest"] as? String, digest.hasPrefix("sha256:"), digest.count == 71 else { return nil }
        self.version = version
        self.page = page
        self.download = download
        self.bytes = bytes
        sha256 = String(digest.dropFirst(7)).lowercased()
        notes = Self.readable(json["body"] as? String ?? "")
    }

    /// The notes up to how to install by hand, which nobody updating from inside the app needs.
    static func readable(_ body: String) -> String {
        let lines = body.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
        let end = lines.firstIndex { $0.lowercased().hasPrefix("## install") } ?? lines.count
        return lines[..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
