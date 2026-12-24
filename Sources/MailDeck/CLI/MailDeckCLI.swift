import Foundation

enum MailDeckCLI {
    static let commands: Set<String> = [
        "accounts", "list", "search", "read", "send", "test", "export", "import",
        "help", "--help", "-h", "version", "--version", "-v"
    ]

    static func shouldRunCLI(args: [String]) -> Bool {
        guard args.count >= 2 else { return false }
        let first = args[1]
        // macOS Finder/LaunchServices passes `-psn_...` when opening a .app bundle
        if first.hasPrefix("-psn_") { return false }
        return commands.contains(first) || !first.hasPrefix("-NS")
    }

    static func runAndExit(args: [String]) -> Never {
        let semaphore = DispatchSemaphore(value: 0)
        var exitCode: Int32 = 0
        Task {
            do {
                try await dispatch(args: Array(args.dropFirst()))
            } catch {
                fputs("错误：\(error.localizedDescription)\n", stderr)
                exitCode = 1
            }
            semaphore.signal()
        }
        semaphore.wait()
        exit(exitCode)
    }

    private static func dispatch(args: [String]) async throws {
        guard let cmd = args.first else {
            printUsage()
            return
        }
        let rest = Array(args.dropFirst())
        switch cmd {
        case "help", "--help", "-h":
            printUsage()
        case "version", "--version", "-v":
            print("MailDeck 1.0.0")
        case "accounts":
            try cmdAccounts(rest)
        case "list":
            try await cmdList(rest)
        case "search":
            try await cmdSearch(rest)
        case "read":
            try await cmdRead(rest)
        case "send":
            try await cmdSend(rest)
        case "test":
            try await cmdTest(rest)
        case "export":
            try cmdExport(rest)
        case "import":
            try cmdImport(rest)
        default:
            printUsage()
            throw MailClientError.protocolError("未知命令：\(cmd)")
        }
    }

    // MARK: - Commands

    private static func cmdAccounts(_ args: [String]) throws {
        let asJSON = args.contains("--json")
        let store = AccountStore.shared
        let accounts = store.loadAccounts()
        if asJSON {
            let rows = accounts.map { acc in
                [
                    "id": acc.id.uuidString,
                    "email": acc.email,
                    "displayName": acc.displayName,
                    "provider": acc.provider.rawValue,
                    "imap": "\(acc.imapHost):\(acc.imapPort)",
                    "smtp": "\(acc.smtpHost):\(acc.smtpPort)",
                    "hasPassword": (store.password(for: acc.id)?.isEmpty == false) ? "true" : "false"
                ]
            }
            printJSON(rows)
            return
        }
        if accounts.isEmpty {
            print("尚未配置任何邮箱账号。")
            return
        }
        for acc in accounts {
            let status = (store.password(for: acc.id)?.isEmpty == false) ? "已配置凭据" : "缺少凭据"
            print("- \(acc.email) (\(acc.provider.displayName), \(status))  IMAP \(acc.imapHost):\(acc.imapPort)  SMTP \(acc.smtpHost):\(acc.smtpPort)")
        }
    }

    private static func cmdList(_ args: [String]) async throws {
        let opts = parseOptions(args)
        let (acc, pw) = try resolveAccount(emailOption: opts.values["--account"])
        let folder = opts.values["--folder"] ?? "INBOX"
        let limit = Int(opts.values["--limit"] ?? "") ?? defaultFetchLimit()
        let asJSON = opts.flags.contains("--json")

        let client = IMAPClient()
        try await client.connectAndLogin(account: acc, password: pw)
        let result = try await client.fetchRecentMessages(account: acc, folder: folder, limit: limit)
        await client.logout()

        if asJSON {
            printJSON(result.messages.map(messageSummaryDict))
            return
        }
        print("[\(acc.email) / \(folder)] 共 \(result.totalExists) 封，显示最新 \(result.messages.count) 封：")
        for m in result.messages {
            let readMark = m.isRead ? " " : "*"
            print("\(readMark) [UID \(m.uid)] \(m.formattedDate) | \(m.senderName) | \(m.subject)")
        }
    }

    private static func cmdSearch(_ args: [String]) async throws {
        let opts = parseOptions(args)
        guard let query = opts.positionals.first, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MailClientError.protocolError("用法：maildeck search <关键词> [--account <邮箱>] [--folder <文件夹>] [--limit <数量>] [--json]")
        }
        let (acc, pw) = try resolveAccount(emailOption: opts.values["--account"])
        let folder = opts.values["--folder"] ?? "INBOX"
        let limit = Int(opts.values["--limit"] ?? "") ?? defaultFetchLimit()
        let asJSON = opts.flags.contains("--json")

        let client = IMAPClient()
        try await client.connectAndLogin(account: acc, password: pw)
        let result = try await client.searchMessages(account: acc, folder: folder, query: query, limit: limit)
        await client.logout()

        if asJSON {
            printJSON(result.messages.map(messageSummaryDict))
            return
        }
        print("[\(acc.email) / \(folder)] 搜索「\(query)」匹配 \(result.totalMatches) 封，显示最新 \(result.messages.count) 封：")
        for m in result.messages {
            let readMark = m.isRead ? " " : "*"
            print("\(readMark) [UID \(m.uid)] \(m.formattedDate) | \(m.senderName) | \(m.subject)")
        }
    }

    private static func cmdRead(_ args: [String]) async throws {
        let opts = parseOptions(args)
        guard let uid = opts.positionals.first, !uid.isEmpty else {
            throw MailClientError.protocolError("用法：maildeck read <UID> [--account <邮箱>] [--folder <文件夹>] [--html] [--json]")
        }
        let (acc, pw) = try resolveAccount(emailOption: opts.values["--account"])
        let folder = opts.values["--folder"] ?? "INBOX"
        let wantHTML = opts.flags.contains("--html")
        let asJSON = opts.flags.contains("--json")

        let client = IMAPClient()
        try await client.connectAndLogin(account: acc, password: pw)
        let body = try await client.fetchMessageBody(folder: folder, uid: uid)
        await client.logout()

        let sanitizedHTML = body.html.map { PrivacySanitizer.sanitize(html: $0, blockRemoteImages: true).sanitizedHTML }

        if asJSON {
            var dict: [String: Any] = [
                "account": acc.email,
                "folder": folder,
                "uid": uid,
                "plain": body.plain
            ]
            if wantHTML, let sanitizedHTML {
                dict["html_sanitized"] = sanitizedHTML
            }
            printJSONAny(dict)
            return
        }
        if wantHTML, let sanitizedHTML {
            print(sanitizedHTML)
        } else {
            print(body.plain)
        }
    }

    private static func cmdSend(_ args: [String]) async throws {
        let opts = parseOptions(args)
        guard let toRaw = opts.values["--to"], !toRaw.isEmpty else {
            throw MailClientError.protocolError("用法：maildeck send --to <收件人> [--cc <抄送>] --subject <主题> (--body <正文> | --body-file <文件>) [--account <发件人>]")
        }
        let subject = opts.values["--subject"] ?? ""
        let body: String
        if let bodyFile = opts.values["--body-file"] {
            body = try String(contentsOfFile: bodyFile, encoding: .utf8)
        } else if let b = opts.values["--body"] {
            body = b
        } else {
            throw MailClientError.protocolError("请通过 --body 或 --body-file 指定邮件正文。")
        }

        let (acc, pw) = try resolveAccount(emailOption: opts.values["--account"])
        let toList = splitAddresses(toRaw)
        let ccList = splitAddresses(opts.values["--cc"] ?? "")

        let smtp = SMTPClient()
        try await smtp.sendMail(account: acc, password: pw, to: toList, cc: ccList, subject: subject, body: body)
        print("发送成功：\(acc.email) -> \(toList.joined(separator: ", "))")
    }

    private static func cmdTest(_ args: [String]) async throws {
        let opts = parseOptions(args)
        let store = AccountStore.shared
        let targets: [MailAccount]
        if let emailOpt = opts.values["--account"] {
            let (acc, _) = try resolveAccount(emailOption: emailOpt)
            targets = [acc]
        } else {
            targets = store.loadAccounts()
        }
        guard !targets.isEmpty else {
            throw MailClientError.protocolError("尚未配置任何邮箱账号。")
        }

        var failed = false
        for acc in targets {
            guard let pw = store.password(for: acc.id), !pw.isEmpty else {
                print("[\(acc.email)] 缺少授权码/密码")
                failed = true
                continue
            }
            var imapMsg = ""
            var smtpMsg = ""
            let imap = IMAPClient()
            do {
                try await imap.connectAndLogin(account: acc, password: pw)
                await imap.logout()
                imapMsg = "IMAP OK"
            } catch {
                await imap.logout()
                imapMsg = "IMAP FAIL (\(error.localizedDescription))"
                failed = true
            }
            let smtp = SMTPClient()
            do {
                try await smtp.testLogin(account: acc, password: pw)
                smtpMsg = "SMTP OK"
            } catch {
                smtpMsg = "SMTP FAIL (\(error.localizedDescription))"
                failed = true
            }
            print("[\(acc.email)] \(imapMsg) | \(smtpMsg)")
        }
        if failed {
            throw MailClientError.protocolError("部分账号连接测试未通过。")
        }
    }

    private static func cmdExport(_ args: [String]) throws {
        let opts = parseOptions(args)
        guard let outPath = opts.positionals.first, !outPath.isEmpty else {
            throw MailClientError.protocolError("用法：maildeck export <输出文件.json> [--no-passwords] [--no-settings]")
        }
        let store = AccountStore.shared
        let accounts = store.loadAccounts()
        let includePasswords = !opts.flags.contains("--no-passwords")
        let includeSettings = !opts.flags.contains("--no-settings")
        let data = try ConfigTransferService.exportBundle(
            accounts: accounts,
            credentials: store.loadCredentials(),
            includePasswords: includePasswords,
            includeSettings: includeSettings,
            defaultPlainText: defaultPlainTextSetting(),
            fetchLimit: defaultFetchLimit()
        )
        let url = URL(fileURLWithPath: (outPath as NSString).expandingTildeInPath)
        try ConfigTransferService.writeSecureFile(data, to: url)
        print("已导出 \(accounts.count) 个账号到 \(url.path)（权限 600）")
    }

    private static func cmdImport(_ args: [String]) throws {
        let opts = parseOptions(args)
        guard let inPath = opts.positionals.first, !inPath.isEmpty else {
            throw MailClientError.protocolError("用法：maildeck import <配置文件.json|csv|txt>")
        }
        let url = URL(fileURLWithPath: (inPath as NSString).expandingTildeInPath)
        let parsed = try ConfigTransferService.parseImportFile(at: url)
        let store = AccountStore.shared
        var accounts = store.loadAccounts()
        var added = 0
        var updated = 0
        var skipped = 0

        for item in parsed.accounts {
            let norm = item.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let idx = accounts.firstIndex(where: { $0.email.lowercased() == norm }) {
                guard let resolved = ConfigTransferService.resolveAccount(from: item, existingID: accounts[idx].id) else {
                    skipped += 1
                    continue
                }
                accounts[idx] = resolved
                if let pw = item.password, !pw.isEmpty {
                    try store.savePassword(pw, for: resolved.id)
                }
                updated += 1
            } else {
                guard let resolved = ConfigTransferService.resolveAccount(from: item, existingID: nil) else {
                    skipped += 1
                    continue
                }
                accounts.append(resolved)
                if let pw = item.password, !pw.isEmpty {
                    try store.savePassword(pw, for: resolved.id)
                }
                added += 1
            }
        }
        try store.saveAccounts(accounts)
        var appliedSettings = false
        if let s = parsed.settings {
            if let pt = s.defaultPlainText {
                UserDefaults.standard.set(pt, forKey: "defaultPlainText")
                appliedSettings = true
            }
            if let lim = s.fetchLimit, lim > 0 {
                UserDefaults.standard.set(lim, forKey: "fetchLimit")
                appliedSettings = true
            }
        }
        let summary = ConfigImportSummary(added: added, updated: updated, skipped: skipped, appliedSettings: appliedSettings)
        print(summary.description)
    }

    // MARK: - Helpers

    private struct ParsedOptions {
        var positionals: [String] = []
        var values: [String: String] = [:]
        var flags: Set<String> = []
    }

    private static func parseOptions(_ args: [String]) -> ParsedOptions {
        var opts = ParsedOptions()
        let valuedFlags: Set<String> = ["--account", "--folder", "--limit", "--to", "--cc", "--subject", "--body", "--body-file"]
        var i = 0
        while i < args.count {
            let arg = args[i]
            if valuedFlags.contains(arg), i + 1 < args.count {
                opts.values[arg] = args[i + 1]
                i += 2
            } else if arg.hasPrefix("--") || arg.hasPrefix("-") {
                opts.flags.insert(arg)
                i += 1
            } else {
                opts.positionals.append(arg)
                i += 1
            }
        }
        return opts
    }

    private static func resolveAccount(emailOption: String?) throws -> (MailAccount, String) {
        let store = AccountStore.shared
        let accounts = store.loadAccounts()
        let acc: MailAccount
        if let target = emailOption?.trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty {
            guard let found = accounts.first(where: { $0.email.lowercased() == target.lowercased() }) else {
                throw MailClientError.protocolError("未找到账号：\(target)")
            }
            acc = found
        } else {
            guard let first = accounts.first else {
                throw MailClientError.protocolError("尚未配置任何邮箱账号，请先在 GUI 或使用 maildeck import 添加。")
            }
            acc = first
        }
        guard let pw = store.password(for: acc.id), !pw.isEmpty else {
            throw MailClientError.missingPassword
        }
        return (acc, pw)
    }

    private static func splitAddresses(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "，" || $0 == "；" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func defaultFetchLimit() -> Int {
        let saved = UserDefaults.standard.integer(forKey: "fetchLimit")
        return saved > 0 ? saved : 35
    }

    private static func defaultPlainTextSetting() -> Bool {
        if UserDefaults.standard.object(forKey: "defaultPlainText") == nil { return true }
        return UserDefaults.standard.bool(forKey: "defaultPlainText")
    }

    private static func messageSummaryDict(_ m: MailMessage) -> [String: Any] {
        [
            "uid": m.uid,
            "folder": m.folder,
            "subject": m.subject,
            "from": m.from,
            "to": m.to,
            "date": m.formattedDate,
            "rawDate": m.dateString,
            "isRead": m.isRead
        ]
    }

    private static func printJSON(_ obj: [[String: Any]]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else { return }
        print(str)
    }

    private static func printJSONAny(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else { return }
        print(str)
    }

    private static func printUsage() {
        print("""
        MailDeck CLI（macOS 邮箱命令行工具）

        用法：
          maildeck accounts [--json]
          maildeck list [--account <邮箱>] [--folder <文件夹>] [--limit <数量>] [--json]
          maildeck search <关键词> [--account <邮箱>] [--folder <文件夹>] [--limit <数量>] [--json]
          maildeck read <UID> [--account <邮箱>] [--folder <文件夹>] [--html] [--json]
          maildeck send --to <收件人[,收件人]> [--cc <抄送>] --subject <主题> (--body <正文> | --body-file <路径>) [--account <发件人>]
          maildeck test [--account <邮箱>]
          maildeck export <输出文件.json> [--no-passwords] [--no-settings]
          maildeck import <配置文件.json|csv|txt>
          maildeck help | version

        说明：
          - read 默认输出纯文本，--html 会输出已剥离远程图片/追踪像素/脚本的 HTML。
          - list / search / read 均使用 BODY.PEEK，不会自动向发件方发起任何图片或脚本请求。
        """)
    }
}
