import Foundation
import SwiftUI

@MainActor
final class MailViewModel: ObservableObject {
    @Published var accounts: [MailAccount] = []
    @Published var selectedAccountID: String?
    @Published var foldersByAccount: [String: [MailFolder]] = [:]
    @Published var selectedFolderName: String = "INBOX"
    @Published var messages: [MailMessage] = []
    @Published var totalExists: Int = 0
    @Published var searchText: String = ""
    @Published var activeServerQuery: String = ""
    @Published var serverMatchCount: Int = 0

    @Published var defaultPlainText: Bool {
        didSet { UserDefaults.standard.set(defaultPlainText, forKey: "maildeck.ios.defaultPlainText") }
    }
    @Published var fetchLimit: Int {
        didSet { UserDefaults.standard.set(fetchLimit, forKey: "maildeck.ios.fetchLimit") }
    }

    @Published var isLoadingList = false
    @Published var isLoadingBody = false
    @Published var isSending = false
    @Published var errorMessage: String?
    @Published var statusNote: String = "就绪"

    private let store = AccountStore.shared

    init() {
        if UserDefaults.standard.object(forKey: "maildeck.ios.defaultPlainText") == nil {
            self.defaultPlainText = true
        } else {
            self.defaultPlainText = UserDefaults.standard.bool(forKey: "maildeck.ios.defaultPlainText")
        }
        let savedLimit = UserDefaults.standard.integer(forKey: "maildeck.ios.fetchLimit")
        self.fetchLimit = savedLimit > 0 ? savedLimit : 35
        reloadAccounts()
    }

    var selectedAccount: MailAccount? {
        accounts.first(where: { $0.id == selectedAccountID })
    }

    var currentFolders: [MailFolder] {
        guard let id = selectedAccountID else { return MailFolder.defaultFolders() }
        return foldersByAccount[id] ?? MailFolder.defaultFolders()
    }

    var filteredMessages: [MailMessage] {
        if !activeServerQuery.isEmpty && searchText.trimmingCharacters(in: .whitespacesAndNewlines) == activeServerQuery {
            return messages
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return messages }
        return messages.filter {
            $0.subject.lowercased().contains(q)
            || $0.from.lowercased().contains(q)
            || $0.plainBody.lowercased().contains(q)
        }
    }

    func reloadAccounts() {
        accounts = store.loadAccounts()
        for a in accounts where foldersByAccount[a.id] == nil {
            foldersByAccount[a.id] = MailFolder.defaultFolders()
        }
        if selectedAccountID == nil || !accounts.contains(where: { $0.id == selectedAccountID }) {
            selectedAccountID = accounts.first?.id
        }
    }

    func selectAccount(_ account: MailAccount) {
        selectedAccountID = account.id
        selectedFolderName = "INBOX"
        activeServerQuery = ""
        searchText = ""
        messages = []
        Task { await refresh() }
    }

    func selectFolder(_ name: String) {
        selectedFolderName = name
        activeServerQuery = ""
        Task { await refresh() }
    }

    func refresh() async {
        guard let account = selectedAccount else {
            statusNote = "请先添加邮箱"
            return
        }
        guard let pw = store.password(for: account.id), !pw.isEmpty else {
            errorMessage = MailClientError.missingPassword.localizedDescription
            return
        }
        isLoadingList = true
        errorMessage = nil
        statusNote = "正在同步..."
        let folder = selectedFolderName
        let limit = fetchLimit
        let client = IMAPClient()
        do {
            try await client.connectAndLogin(account: account, password: pw)
            if (foldersByAccount[account.id]?.count ?? 0) <= 1 {
                foldersByAccount[account.id] = try await client.listFolders()
            }
            let (list, exists) = try await client.fetchRecent(account: account, folder: folder, limit: limit)
            await client.logout()
            activeServerQuery = ""
            serverMatchCount = 0
            messages = list
            totalExists = exists
            statusNote = "共 \(exists) 封（显示最新 \(list.count) 封）"
        } catch {
            await client.logout()
            errorMessage = error.localizedDescription
            statusNote = "同步失败"
        }
        isLoadingList = false
    }

    func searchServer() async {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { await refresh(); return }
        guard let account = selectedAccount, let pw = store.password(for: account.id), !pw.isEmpty else { return }
        isLoadingList = true
        errorMessage = nil
        activeServerQuery = q
        let client = IMAPClient()
        do {
            try await client.connectAndLogin(account: account, password: pw)
            let (list, matches) = try await client.search(account: account, folder: selectedFolderName, query: q, limit: fetchLimit)
            await client.logout()
            messages = list
            serverMatchCount = matches
            statusNote = "搜索「\(q)」匹配 \(matches) 封"
        } catch {
            await client.logout()
            errorMessage = error.localizedDescription
        }
        isLoadingList = false
    }

    func loadBody(for message: MailMessage) async -> MailMessage {
        if message.isBodyLoaded { return message }
        guard let account = accounts.first(where: { $0.id == message.accountID }),
              let pw = store.password(for: account.id), !pw.isEmpty else { return message }
        isLoadingBody = true
        defer { isLoadingBody = false }
        let client = IMAPClient()
        do {
            try await client.connectAndLogin(account: account, password: pw)
            let body = try await client.fetchBody(folder: message.folder, uid: message.uid)
            if !message.isRead {
                try? await client.markRead(folder: message.folder, uid: message.uid)
            }
            await client.logout()
            var updated = message
            updated.plainBody = body.plain
            updated.htmlBody = body.html
            updated.isRead = true
            updated.isBodyLoaded = true
            if let idx = messages.firstIndex(where: { $0.id == message.id }) {
                messages[idx] = updated
            }
            return updated
        } catch {
            await client.logout()
            errorMessage = error.localizedDescription
            return message
        }
    }

    func send(from accountID: String, to: String, cc: String, subject: String, body: String) async throws {
        guard let acc = accounts.first(where: { $0.id == accountID }),
              let pw = store.password(for: acc.id), !pw.isEmpty else {
            throw MailClientError.missingPassword
        }
        isSending = true
        defer { isSending = false }
        let toList = to.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "，" || $0 == "；" }).map(String.init)
        let ccList = cc.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "，" || $0 == "；" }).map(String.init)
        let smtp = SMTPClient()
        try await smtp.sendMail(account: acc, password: pw, to: toList, cc: ccList, subject: subject, body: body)
    }

    func saveAccount(_ account: MailAccount, password: String) {
        var list = accounts
        if let idx = list.firstIndex(where: { $0.id == account.id }) {
            list[idx] = account
        } else {
            list.append(account)
        }
        try? store.saveAccounts(list)
        if !password.isEmpty { store.savePassword(password, for: account.id) }
        accounts = list
        if selectedAccountID == nil { selectedAccountID = account.id }
    }

    func deleteAccount(_ account: MailAccount) {
        var list = accounts
        list.removeAll { $0.id == account.id }
        try? store.saveAccounts(list)
        store.deletePassword(for: account.id)
        accounts = list
        if selectedAccountID == account.id {
            selectedAccountID = list.first?.id
            messages = []
        }
    }

    func storedPassword(for id: String) -> String {
        store.password(for: id) ?? ""
    }

    func exportData(includePasswords: Bool) throws -> Data {
        try ConfigTransferService.exportJSON(
            accounts: accounts,
            credentials: store.allCredentials(),
            includePasswords: includePasswords,
            defaultPlainText: defaultPlainText,
            fetchLimit: fetchLimit
        )
    }

    func importData(_ data: Data) throws -> ImportSummary {
        let parsed = try ConfigTransferService.parse(data: data)
        var list = accounts
        var added = 0, updated = 0, skipped = 0
        for item in parsed.accounts {
            let email = item.email.trimmingCharacters(in: .whitespacesAndNewlines)
            guard email.contains("@") else { skipped += 1; continue }
            let preset = item.provider ?? MailProviderPreset.infer(for: email)
            let resolved = MailAccount(
                id: list.first(where: { $0.email.lowercased() == email.lowercased() })?.id ?? item.id ?? UUID().uuidString.uppercased(),
                email: email,
                displayName: (item.displayName ?? "").isEmpty ? (preset == .custom ? email : preset.displayName) : item.displayName!,
                provider: preset,
                imapHost: (item.imapHost ?? "").isEmpty ? preset.imapHost : item.imapHost!,
                imapPort: item.imapPort ?? preset.imapPort,
                imapSecurity: item.imapSecurity ?? preset.imapSecurity,
                smtpHost: (item.smtpHost ?? "").isEmpty ? preset.smtpHost : item.smtpHost!,
                smtpPort: item.smtpPort ?? preset.smtpPort,
                smtpSecurity: item.smtpSecurity ?? preset.smtpSecurity,
                username: item.username
            )
            if let idx = list.firstIndex(where: { $0.email.lowercased() == email.lowercased() }) {
                list[idx] = resolved
                updated += 1
            } else {
                list.append(resolved)
                added += 1
            }
            if let pw = item.password, !pw.isEmpty {
                store.savePassword(pw, for: resolved.id)
            }
        }
        try store.saveAccounts(list)
        accounts = list
        var applied = false
        if let s = parsed.settings {
            if let pt = s.defaultPlainText { defaultPlainText = pt; applied = true }
            if let l = s.fetchLimit, l > 0 { fetchLimit = l; applied = true }
        }
        if selectedAccountID == nil { selectedAccountID = list.first?.id }
        return ImportSummary(added: added, updated: updated, skipped: skipped, appliedSettings: applied)
    }
}
