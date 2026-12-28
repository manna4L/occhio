import Foundation
import Security

struct AppError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Aspetta che la condizione diventi vera. Restituisce false se scade il tempo.
@MainActor
func waitUntil(seconds: Double, _ condition: () -> Bool) async throws -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition() {
        if Date() >= deadline { return false }
        try await Task.sleep(for: .milliseconds(100))
    }
    return true
}

/// La chiave API resta solo nel portachiavi di questo iPhone.
enum KeyStore {
    static let claude = "anthropic-api-key"


    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.occhio.assistente",
            kSecAttrAccount as String: account,
        ]
    }

    static func load(_ account: String = claude) -> String? {
        var request = query(account)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ key: String, as account: String = claude) -> Bool {
        SecItemDelete(query(account) as CFDictionary)
        guard !key.isEmpty else { return true }
        var item = query(account)
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
