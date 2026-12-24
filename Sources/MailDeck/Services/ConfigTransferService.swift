import Foundation

struct ExportedSettings: Codable {
    var defaultPlainText: Bool?
    var fetchLimit: Int?
}

struct ExportedAccount: Codable {
    var id: UUID?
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

struct ConfigImportSummary {
    var added: Int
    var updated: Int
    var skipped: Int
    var appliedSettings: Bool

    var description: String {
        var parts: [String] = []
        if added > 0 { parts.append("新增 \(added) 个") }
        if updated > 0 { parts.append("更新 \(updated) 个") }
        if skipped > 0 { parts.append("跳过 \(skipped) 条无效项") }
        if appliedSettings { parts.append("已同步偏好设置") }
        if parts.isEmpty { return "未发现可导入的账号。" }
        return "导入完成：" + parts.joined(separator: "，")
    }
}

enum ConfigTransferService {
    static func exportBundle(
        accounts: [MailAccount],
        credentials: [String: String],
        includePasswords: Bool,
        includeSettings: Bool,
        defaultPlainText: Bool,
        fetchLimit: Int
    ) throws -> Data {
        let iso = ISO8601DateFormatter()
        let exportedAccounts = accounts.map { acc in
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
                password: includePasswords ? credentials[acc.id.uuidString] : nil
            )
        }
        let settings = includeSettings
            ? ExportedSettings(defaultPlainText: defaultPlainText, fetchLimit: fetchLimit)
            : nil
        let bundle = MailDeckConfigBundle(
            version: 1,
            exportedAt: iso.string(from: Date()),
            settings: settings,
            accounts: exportedAccounts
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(bundle)
    }

    static func writeSecureFile(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func parseImportFile(at url: URL) throws -> (accounts: [ExportedAccount], settings: ExportedSettings?) {
        let data = try Data(contentsOf: url)
        let ext = url.pathExtension.lowercased()

        // 1. Try full MailDeckConfigBundle JSON
        if let bundle = try? JSONDecoder().decode(MailDeckConfigBundle.self, from: data),
           !bundle.accounts.isEmpty || bundle.settings != nil {
            return (bundle.accounts, bundle.settings)
        }

        // 2. Try plain JSON array of ExportedAccount
        if let array = try? JSONDecoder().decode([ExportedAccount].self, from: data) {
            return (array, nil)
        }

        // 3. Try CSV / TXT lines: email,password  or  email:password  or  email,displayName,password
        if ext == "csv" || ext == "txt" || !data.isEmpty,
           let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) {
            let parsed = parseDelimitedLines(text)
            if !parsed.isEmpty {
                return (parsed, nil)
            }
        }

        throw MailClientError.protocolError("无法识别配置文件格式，请使用 MailDeck 导出的 JSON、账号数组 JSON 或「邮箱,授权码」文本/CSV 文件。")
    }

    static func parseDelimitedLines(_ text: String) -> [ExportedAccount] {
        var result: [ExportedAccount] = []
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }

            let parts: [String]
            if line.contains(",") {
                parts = line.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'"))) }
            } else if line.contains("\t") {
                parts = line.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            } else if line.contains("----") {
                parts = line.components(separatedBy: "----").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            } else if let colon = line.firstIndex(of: ":") {
                let left = String(line[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                parts = [left, right]
            } else {
                parts = [line]
            }

            guard let email = parts.first, email.contains("@") else { continue }
            let displayName: String?
            let password: String?
            if parts.count >= 3 {
                displayName = parts[1].isEmpty ? nil : parts[1]
                password = parts[2].isEmpty ? nil : parts[2]
            } else if parts.count == 2 {
                displayName = nil
                password = parts[1].isEmpty ? nil : parts[1]
            } else {
                displayName = nil
                password = nil
            }
            result.append(ExportedAccount(email: email, displayName: displayName, password: password))
        }
        return result
    }

    static func inferPreset(for email: String) -> MailProviderPreset {
        let lower = email.lowercased()
        if lower.hasSuffix("@qq.com") || lower.hasSuffix("@foxmail.com") { return .qq }
        if lower.hasSuffix("@163.com") { return .netease163 }
        if lower.hasSuffix("@126.com") { return .netease126 }
        if lower.hasSuffix("@gmail.com") || lower.hasSuffix("@googlemail.com") { return .gmail }
        if lower.hasSuffix("@outlook.com") || lower.hasSuffix("@hotmail.com") || lower.hasSuffix("@live.com") { return .outlook }
        if lower.hasSuffix("@icloud.com") || lower.hasSuffix("@me.com") || lower.hasSuffix("@mac.com") { return .icloud }
        if lower.contains("feishu") { return .feishu }
        if lower.contains("aliyun") { return .aliyun }
        return .custom
    }

    static func resolveAccount(from exported: ExportedAccount, existingID: UUID?) -> MailAccount? {
        let email = exported.email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard email.contains("@") else { return nil }
        let preset = exported.provider ?? inferPreset(for: email)
        let displayName = (exported.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return MailAccount(
            id: existingID ?? exported.id ?? UUID(),
            email: email,
            displayName: displayName.isEmpty ? (preset == .custom ? email : preset.displayName) : displayName,
            provider: preset,
            imapHost: (exported.imapHost ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? preset.imapHost : exported.imapHost!.trimmingCharacters(in: .whitespacesAndNewlines),
            imapPort: exported.imapPort ?? preset.imapPort,
            imapSecurity: exported.imapSecurity ?? preset.imapSecurity,
            smtpHost: (exported.smtpHost ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? preset.smtpHost : exported.smtpHost!.trimmingCharacters(in: .whitespacesAndNewlines),
            smtpPort: exported.smtpPort ?? preset.smtpPort,
            smtpSecurity: exported.smtpSecurity ?? preset.smtpSecurity,
            username: exported.username
        )
    }
}
