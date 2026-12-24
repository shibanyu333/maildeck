import Foundation
import Security

final class AccountStore {
    static let shared = AccountStore()

    private let accountsKey = "maildeck.ios.accounts.v1"
    private let service = "com.shibanyu.maildeck.ios"

    private init() {}

    func loadAccounts() -> [MailAccount] {
        guard let data = UserDefaults.standard.data(forKey: accountsKey) else { return [] }
        return (try? JSONDecoder().decode([MailAccount].self, from: data)) ?? []
    }

    func saveAccounts(_ accounts: [MailAccount]) throws {
        let data = try JSONEncoder().encode(accounts)
        UserDefaults.standard.set(data, forKey: accountsKey)
    }

    func password(for accountID: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func savePassword(_ password: String, for accountID: String) {
        let data = Data(password.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountID
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(attrs as CFDictionary, nil)
    }

    func deletePassword(for accountID: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountID
        ]
        SecItemDelete(query as CFDictionary)
    }

    func allCredentials() -> [String: String] {
        var dict: [String: String] = [:]
        for acc in loadAccounts() {
            if let pw = password(for: acc.id), !pw.isEmpty {
                dict[acc.id] = pw
            }
        }
        return dict
    }
}
