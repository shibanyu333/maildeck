import Foundation

final class AccountStore {
    static let shared = AccountStore()

    let directoryURL: URL
    private let accountsURL: URL
    private let credentialsURL: URL

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        directoryURL = appSupport.appendingPathComponent("MailDeck", isDirectory: true)
        accountsURL = directoryURL.appendingPathComponent("accounts.json")
        credentialsURL = directoryURL.appendingPathComponent("credentials.json")
        ensureDirectory()
    }

    private func ensureDirectory() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } else {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
        }
    }

    private func writeSecureJSON(_ data: Data, to url: URL) throws {
        ensureDirectory()
        try data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func loadAccounts() -> [MailAccount] {
        guard let data = try? Data(contentsOf: accountsURL) else { return [] }
        return (try? JSONDecoder().decode([MailAccount].self, from: data)) ?? []
    }

    func saveAccounts(_ accounts: [MailAccount]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(accounts)
        try writeSecureJSON(data, to: accountsURL)
    }

    func loadCredentials() -> [String: String] {
        guard let data = try? Data(contentsOf: credentialsURL) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    func password(for accountID: UUID) -> String? {
        loadCredentials()[accountID.uuidString]
    }

    func savePassword(_ password: String, for accountID: UUID) throws {
        var creds = loadCredentials()
        creds[accountID.uuidString] = password
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(creds)
        try writeSecureJSON(data, to: credentialsURL)
    }

    func deletePassword(for accountID: UUID) throws {
        var creds = loadCredentials()
        creds.removeValue(forKey: accountID.uuidString)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(creds)
        try writeSecureJSON(data, to: credentialsURL)
    }
}
