import Foundation

enum SecurityMode: String, Codable, CaseIterable, Identifiable {
    case ssl = "ssl"
    case starttls = "starttls"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ssl: return "SSL/TLS"
        case .starttls: return "STARTTLS"
        }
    }
}

enum MailProviderPreset: String, Codable, CaseIterable, Identifiable {
    case qq = "qq"
    case qqExmail = "qqExmail"
    case netease163 = "netease163"
    case netease126 = "netease126"
    case gmail = "gmail"
    case outlook = "outlook"
    case icloud = "icloud"
    case aliyun = "aliyun"
    case feishu = "feishu"
    case custom = "custom"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .qq: return "QQ 邮箱"
        case .qqExmail: return "QQ 企业邮"
        case .netease163: return "163 邮箱"
        case .netease126: return "126 邮箱"
        case .gmail: return "Gmail"
        case .outlook: return "Outlook"
        case .icloud: return "iCloud"
        case .aliyun: return "阿里企业邮"
        case .feishu: return "飞书邮箱"
        case .custom: return "自定义"
        }
    }

    var smtpHost: String {
        switch self {
        case .qq: return "smtp.qq.com"
        case .qqExmail: return "smtp.exmail.qq.com"
        case .netease163: return "smtp.163.com"
        case .netease126: return "smtp.126.com"
        case .gmail: return "smtp.gmail.com"
        case .outlook: return "smtp.office365.com"
        case .icloud: return "smtp.mail.me.com"
        case .aliyun: return "smtp.qiye.aliyun.com"
        case .feishu: return "smtp.feishu.cn"
        case .custom: return ""
        }
    }

    var smtpPort: Int {
        switch self {
        case .outlook, .icloud: return 587
        default: return 465
        }
    }

    var smtpSecurity: SecurityMode {
        switch self {
        case .outlook, .icloud: return .starttls
        default: return .ssl
        }
    }

    var imapHost: String {
        switch self {
        case .qq: return "imap.qq.com"
        case .qqExmail: return "imap.exmail.qq.com"
        case .netease163: return "imap.163.com"
        case .netease126: return "imap.126.com"
        case .gmail: return "imap.gmail.com"
        case .outlook: return "outlook.office365.com"
        case .icloud: return "imap.mail.me.com"
        case .aliyun: return "imap.qiye.aliyun.com"
        case .feishu: return "imap.feishu.cn"
        case .custom: return ""
        }
    }

    var imapPort: Int { 993 }
    var imapSecurity: SecurityMode { .ssl }

    var authHint: String {
        switch self {
        case .qq, .qqExmail:
            return "请填写 QQ 邮箱 16 位授权码（非登录密码），并在网页端开启 IMAP/SMTP 服务。"
        case .netease163, .netease126:
            return "请填写网易邮箱客户端授权密码。"
        case .gmail:
            return "需开启两步验证后生成「应用专用密码」。"
        case .icloud:
            return "请在 appleid.apple.com 生成「App 专用密码」。"
        case .outlook:
            return "Outlook 个人/企业账号如开启安全限制，需应用密码或相应客户端授权。"
        case .aliyun, .feishu:
            return "如企业启用了客户端专用密码，请填入专用密码。"
        case .custom:
            return "填写服务器要求的密码或授权码。"
        }
    }
}

struct MailAccount: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var email: String
    var displayName: String
    var provider: MailProviderPreset
    var imapHost: String
    var imapPort: Int
    var imapSecurity: SecurityMode
    var smtpHost: String
    var smtpPort: Int
    var smtpSecurity: SecurityMode
    var username: String?

    var effectiveUsername: String {
        let u = (username ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return u.isEmpty ? email : u
    }

    var effectiveDisplayName: String {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? email : name
    }

    static func fromPreset(_ preset: MailProviderPreset, email: String = "", displayName: String = "") -> MailAccount {
        MailAccount(
            email: email,
            displayName: displayName,
            provider: preset,
            imapHost: preset.imapHost,
            imapPort: preset.imapPort,
            imapSecurity: preset.imapSecurity,
            smtpHost: preset.smtpHost,
            smtpPort: preset.smtpPort,
            smtpSecurity: preset.smtpSecurity,
            username: nil
        )
    }
}

struct MailFolder: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var displayName: String
    var systemImage: String

    static func defaultFolders() -> [MailFolder] {
        [
            MailFolder(name: "INBOX", displayName: "收件箱", systemImage: "tray")
        ]
    }
}

struct MailMessage: Identifiable, Hashable {
    var id: String { "\(accountID.uuidString)|\(folder)|\(uid)" }
    var accountID: UUID
    var folder: String
    var uid: String
    var sequenceNumber: Int
    var subject: String
    var from: String
    var to: String
    var cc: String
    var dateString: String
    var date: Date?
    var snippet: String
    var plainBody: String
    var htmlBody: String?
    var isRead: Bool
    var isBodyLoaded: Bool = false

    var senderName: String {
        let trimmed = from.trimmingCharacters(in: .whitespacesAndNewlines)
        if let idx = trimmed.firstIndex(of: "<") {
            let name = trimmed[..<idx].trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
            if !name.isEmpty { return name }
        }
        return trimmed.isEmpty ? "未知发件人" : trimmed
    }

    var senderEmail: String {
        if let start = from.firstIndex(of: "<"), let end = from.firstIndex(of: ">"), start < end {
            return String(from[from.index(after: start)..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return from.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var formattedDate: String {
        guard let date = date else { return dateString }
        let cal = Calendar.current
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        if cal.isDateInToday(date) {
            fmt.dateFormat = "HH:mm"
        } else if cal.isDateInYesterday(date) {
            fmt.dateFormat = "'昨天' HH:mm"
        } else if cal.isDate(date, equalTo: Date(), toGranularity: .year) {
            fmt.dateFormat = "MM/dd HH:mm"
        } else {
            fmt.dateFormat = "yyyy/MM/dd"
        }
        return fmt.string(from: date)
    }
}

enum MailClientError: LocalizedError {
    case invalidHost
    case connectionFailed(String)
    case timeout
    case authenticationFailed(String)
    case protocolError(String)
    case missingPassword
    case unsupportedSecurity(String)

    var errorDescription: String? {
        switch self {
        case .invalidHost:
            return "服务器地址或端口无效。"
        case .connectionFailed(let detail):
            return "连接失败：\(detail)"
        case .timeout:
            return "服务器响应超时，请检查网络、端口或加密方式。"
        case .authenticationFailed(let detail):
            return "登录认证失败：\(detail)"
        case .protocolError(let detail):
            return "协议错误：\(detail)"
        case .missingPassword:
            return "未找到该邮箱的授权码或密码，请在账号设置中填写。"
        case .unsupportedSecurity(let detail):
            return detail
        }
    }
}
