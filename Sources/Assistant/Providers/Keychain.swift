import AssistantCore
import Foundation
import Security

enum Keychain {
    private static let service = "app.spaceleap.Spaceleap"

    private static func query(_ account: String, _ service: String = service) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    static func read(_ account: String, service: String = service) -> Data? {
        var query = query(account, service)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }

    static func write(_ data: Data?, _ account: String) throws {
        guard let data, !data.isEmpty else {
            SecItemDelete(query(account) as CFDictionary)
            return
        }
        var status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(account)
            item[kSecValueData] = data
            item[kSecAttrLabel] = "\(Brand.name)"
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error"])
        }
    }

    static func string(_ account: String) -> String { read(account).map { String(decoding: $0, as: UTF8.self) } ?? "" }
}
