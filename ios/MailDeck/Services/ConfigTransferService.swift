import Foundation

struct ExportedSettings: Codable {
    var defaultPlainText: Bool?
    var fetchLimit: Int?
}

struct ExportedAccount: Codable {
    var id: String?
    var email: String
    var displayName: String?
    var provider: MailProviderPreset?
    var imapHost: String?
    var imapPort: Int?
    var imapSecurity: SecurityMode?
    var smtpHost: String?
    var smtpPort: Int?
    var smtpSecurity: SecurityMode?
    var username: String?
    var password: String?
}

struct MailDeckConfigBundle: Codable {
    var version: Int = 1
    var exportedAt: String
    var settings: ExportedSettings?
    var accounts: [ExportedAccount]
}

struct ImportSummary {
    var added: Int
    var updated: Int
    var skipped: Int
    var appliedSettings: Bool

    var message: String {
        var parts: [String] = []
        if added > 0 { parts.append("新增 \(added) 个") }
        if updated > 0 { parts.append("更新 \(updated) 个") }
        if skipped > 0 { parts.append("跳过 \(skipped) 条") }
        if appliedSettings { parts.append("已同步偏好设置") }
        return parts.isEmpty ? "未发现可导入的账号。" : "导入完成：" + parts.joined(separator: "，")
    }
}

enum ConfigTransferService {
    static func exportJSON(
        accounts: [MailAccount],
        credentials: [String: String],
        includePasswords: Bool,
        defaultPlainText: Bool,
        fetchLimit: Int
    ) throws -> Data {
        let items = accounts.map { acc in
            ExportedAccount(
                id: acc.id,
                email: acc.email,
                displayName: acc.displayName,
                provider: acc.provider,
                imapHost: acc.imapHost,
                imapPort: acc.imapPort,
                imapSecurity: acc.imapSecurity,
                smtpHost: acc.smtpHost,
                smtpPort: acc.smtpPort,
                smtpSecurity: acc.smtpSecurity,
                username: acc.username,
                password: includePasswords ? credentials[acc.id] : nil
            )
        }
        let bundle = MailDeckConfigBundle(
            version: 1,
            exportedAt: ISO8601DateFormatter().string(from: Date()),
            settings: ExportedSettings(defaultPlainText: defaultPlainText, fetchLimit: fetchLimit),
            accounts: items
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(bundle)
    }

    static func parse(data: Data) throws -> (accounts: [ExportedAccount], settings: ExportedSettings?) {
        if let bundle = try? JSONDecoder().decode(MailDeckConfigBundle.self, from: data),
           !bundle.accounts.isEmpty || bundle.settings != nil {
            return (bundle.accounts, bundle.settings)
        }
        if let arr = try? JSONDecoder().decode([ExportedAccount].self, from: data), !arr.isEmpty {
            return (arr, nil)
        }
        if let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) {
            let parsed = parseDelimited(text)
            if !parsed.isEmpty { return (parsed, nil) }
        }
        throw MailClientError.protocolError("无法识别文件格式，支持 MailDeck JSON、账号数组 JSON 或「邮箱,授权码」CSV/TXT。")
    }

    private static func parseDelimited(_ text: String) -> [ExportedAccount] {
        var out: [ExportedAccount] = []
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts: [String]
            if line.contains(",") {
                parts = line.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'"))) }
            } else if line.contains("\t") {
                parts = line.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            } else if line.contains("----") {
                parts = line.components(separatedBy: "----").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            } else if let colon = line.firstIndex(of: ":") {
                parts = [
                    String(line[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines),
                    String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                ]
            } else {
                parts = [line]
            }
            guard let email = parts.first, email.contains("@") else { continue }
            if parts.count >= 3 {
                out.append(ExportedAccount(email: email, displayName: parts[1], password: parts[2]))
            } else if parts.count == 2 {
                out.append(ExportedAccount(email: email, password: parts[1]))
            } else {
                out.append(ExportedAccount(email: email))
            }
        }
        return out
    }
}
