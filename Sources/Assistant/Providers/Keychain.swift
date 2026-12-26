import AssistantCore
import Foundation
import Security

/// Keys and sign-in, kept together in one Keychain item and read at most once each time the app runs.
///
/// Without an Apple Team ID, macOS treats every new build as a different app and asks the user before letting it read an
/// item an earlier build saved. One item, one read and one lasting copy in memory keep that to a single question.
enum Keychain {
    private static let service = "app.spaceleap.Spaceleap"
    private static let account = "secrets"
    /// How secrets were stored before, one item each.
    private static let earlier = ["chatgpt-plan", "api-key-openAI", "api-key-anthropic"]

    private static let lock = NSLock()
    nonisolated(unsafe) private static var loaded: [String: Data]?

    static func read(_ name: String) -> Data? { lock.withLock { try? load()[name] } }

    static func string(_ name: String) -> String { read(name).map { String(decoding: $0, as: UTF8.self) } ?? "" }

    static func write(_ data: Data?, _ name: String) throws {
        try lock.withLock {
            // Saving without having read the rest would erase it, so a refused read stops here.
            var all = try load()
            let new = data.flatMap { $0.isEmpty ? nil : $0 }
            guard all[name] != new else { return }
            all[name] = new
            try save(all)
        }
    }

    private static func load() throws -> [String: Data] {
        if let loaded { return loaded }
        switch fetch(account) {
        case .success(let data?):
            let all = try JSONDecoder().decode([String: Data].self, from: data)
            loaded = all
            return all
        case .success(nil):
            var all: [String: Data] = [:]
            for name in earlier { if let data = try fetch(name).get() { all[name] = data } }
            if all.isEmpty { loaded = all } else {
                try save(all)
                for name in earlier { SecItemDelete(query(name) as CFDictionary) }
            }
            return all
        case .failure(let error): throw error
        }
    }

    private static func save(_ all: [String: Data]) throws {
        let data = try JSONEncoder().encode(all)
        var status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(account)
            item[kSecValueData] = data
            item[kSecAttrLabel] = Brand.name
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw problem(status) }
        loaded = all
    }

    /// Nil means there is no such item, which is different from not being allowed to read it.
    private static func fetch(_ account: String) -> Result<Data?, any Error> {
        var query = query(account)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess { return .success(result as? Data) }
        return status == errSecItemNotFound ? .success(nil) : .failure(problem(status))
    }

    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    private static func problem(_ status: OSStatus) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error"])
    }
}
