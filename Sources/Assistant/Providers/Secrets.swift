import AssistantCore
import CryptoKit
import Foundation
import Security

/// Keys and sign-in, in one private file sealed by this Mac's Secure Enclave.
///
/// The Keychain would be the usual place, but it recognises updates only from paid Apple developers. For everyone else
/// each new version is a stranger, and macOS asks the user for a password after every update. The Secure Enclave asks
/// nothing and its key can't leave this Mac, so a copied or backed-up file is useless elsewhere. Unlike the Keychain, it
/// does not keep out other software already running under the user's own account.
enum Secrets {
    private struct Sealed: Codable {
        /// The Secure Enclave's own encrypted form of the key. Only this Mac's chip can use it.
        var key: Data
        var sender: Data
        var box: Data
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var loaded: [String: Data]?

    static func read(_ name: String) -> Data? { lock.withLock { load()[name] } }

    static func string(_ name: String) -> String { read(name).map { String(decoding: $0, as: UTF8.self) } ?? "" }

    static func write(_ data: Data?, _ name: String) throws {
        try lock.withLock {
            var all = load()
            let new = data.flatMap { $0.isEmpty ? nil : $0 }
            guard all[name] != new else { return }
            all[name] = new
            try save(all)
            loaded = all
        }
    }

    // MARK: File

    private static let file = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "app.spaceleap.Spaceleap").appending(path: "secrets.sealed")

    private static func load() -> [String: Data] {
        if let loaded { return loaded }
        let all: [String: Data]
        if let data = try? Data(contentsOf: file) {
            // A file from another Mac can't be opened here. The user signs in again, which replaces it.
            all = (try? open(data)) ?? [:]
        } else {
            all = EarlierKeychain.take { try save($0) }
        }
        loaded = all
        return all
    }

    private static func save(_ all: [String: Data]) throws {
        guard SecureEnclave.isAvailable else { throw CommandError("This Mac can't store keys safely.") }
        let files = FileManager.default
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try seal(all)
        // Created private from the start, then moved into place, so it is never readable by others or half written.
        let draft = file.deletingLastPathComponent().appending(path: "secrets.\(UUID().uuidString)")
        guard files.createFile(atPath: draft.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw CommandError("The key couldn't be saved.") }
        do { _ = try files.replaceItemAt(file, withItemAt: draft) }
        catch {
            try? files.removeItem(at: draft)
            throw error
        }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    // MARK: Sealing

    private static func seal(_ all: [String: Data]) throws -> Data {
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(), sender = P256.KeyAgreement.PrivateKey()
        let box = try ChaChaPoly.seal(try JSONEncoder().encode(all), using: try secret(sender.sharedSecretFromKeyAgreement(with: key.publicKey)))
        return try JSONEncoder().encode(Sealed(key: key.dataRepresentation, sender: sender.publicKey.rawRepresentation, box: box.combined))
    }

    private static func open(_ data: Data) throws -> [String: Data] {
        let sealed = try JSONDecoder().decode(Sealed.self, from: data)
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: sealed.key)
        let shared = try key.sharedSecretFromKeyAgreement(with: try P256.KeyAgreement.PublicKey(rawRepresentation: sealed.sender))
        return try JSONDecoder().decode([String: Data].self, from: try ChaChaPoly.open(try ChaChaPoly.SealedBox(combined: sealed.box), using: try secret(shared)))
    }

    private static func secret(_ shared: SharedSecret) throws -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("app.spaceleap.secrets.1".utf8), outputByteCount: 32)
    }
}

/// Moves what earlier versions kept in the Keychain. Safe to delete before the first public release.
private enum EarlierKeychain {
    private static let service = "app.spaceleap.Spaceleap"

    static func take(keep: ([String: Data]) throws -> Void) -> [String: Data] {
        var all: [String: Data] = [:], found: [String] = []
        if let data = read("secrets"), let saved = try? JSONDecoder().decode([String: Data].self, from: data) {
            all = saved
            found = ["secrets"]
        } else {
            for name in ["chatgpt-plan", "api-key-openAI", "api-key-anthropic"] { if let data = read(name) { all[name] = data; found.append(name) } }
        }
        guard !all.isEmpty, (try? keep(all)) != nil else { return all }
        for name in found { SecItemDelete(query(name) as CFDictionary) }
        return all
    }

    private static func read(_ account: String) -> Data? {
        var query = query(account)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }

    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }
}
