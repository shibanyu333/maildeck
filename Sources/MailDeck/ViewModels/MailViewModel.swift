import Foundation
import SwiftUI

@MainActor
final class MailViewModel: ObservableObject {
    @Published var accounts: [MailAccount] = []
    @Published var selectedAccountID: UUID?
    @Published var foldersByAccount: [UUID: [MailFolder]] = [:]
    @Published var selectedFolderName: String = "INBOX"
    @Published var messages: [MailMessage] = []
    @Published var totalExists: Int = 0
    @Published var selectedMessageID: String?
    @Published var searchText: String = ""
    @Published var activeServerQuery: String = ""
    @Published var serverMatchCount: Int = 0
    @Published var isSearchingServer: Bool = false

    @Published var defaultPlainText: Bool {
        didSet { UserDefaults.standard.set(defaultPlainText, forKey: "defaultPlainText") }
    }
    @Published var fetchLimit: Int {
        didSet { UserDefaults.standard.set(fetchLimit, forKey: "fetchLimit") }
    }

    @Published var isLoadingList: Bool = false
    @Published var isLoadingBody: Bool = false
    @Published var isSending: Bool = false
    @Published var statusText: String = "就绪"
    @Published var errorMessage: String?

    @Published var showComposeSheet: Bool = false
    @Published var showAccountEditor: Bool = false
    @Published var showSettingsSheet: Bool = false
    @Published var editingAccount: MailAccount?
    @Published var composeDraft: ComposeDraft = ComposeDraft()

    private let store = AccountStore.shared

    struct ComposeDraft {
        var fromAccountID: UUID?
        var to: String = ""
        var cc: String = ""
        var subject: String = ""
        var body: String = ""
    }

    init() {
        if UserDefaults.standard.object(forKey: "defaultPlainText") == nil {
            self.defaultPlainText = true
        } else {
            self.defaultPlainText = UserDefaults.standard.bool(forKey: "defaultPlainText")
        }
        let savedLimit = UserDefaults.standard.integer(forKey: "fetchLimit")
        self.fetchLimit = savedLimit > 0 ? savedLimit : 35

        reloadAccounts()
        if let first = accounts.first {
            selectedAccountID = first.id
            foldersByAccount[first.id] = MailFolder.defaultFolders()
            Task { await refreshCurrentFolder() }
        }
    }

    var selectedAccount: MailAccount? {
        accounts.first(where: { $0.id == selectedAccountID })
    }

    var currentFolders: [MailFolder] {
        guard let id = selectedAccountID else { return [] }
        return foldersByAccount[id] ?? MailFolder.defaultFolders()
    }

    var filteredMessages: [MailMessage] {
        // When showing server search results, show all returned items directly.
        if !activeServerQuery.isEmpty && searchText.trimmingCharacters(in: .whitespacesAndNewlines) == activeServerQuery {
            return messages
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return messages }
        return messages.filter {
            $0.subject.lowercased().contains(q)
            || $0.from.lowercased().contains(q)
            || $0.to.lowercased().contains(q)
            || $0.plainBody.lowercased().contains(q)
        }
    }

    var selectedMessage: MailMessage? {
        messages.first(where: { $0.id == selectedMessageID })
    }

    var unreadCount: Int {
        messages.filter { !$0.isRead }.count
    }

    func reloadAccounts() {
        accounts = store.loadAccounts()
        for acc in accounts where foldersByAccount[acc.id] == nil {
            foldersByAccount[acc.id] = MailFolder.defaultFolders()
        }
        if selectedAccountID == nil {
            selectedAccountID = accounts.first?.id
        } else if let id = selectedAccountID, !accounts.contains(where: { $0.id == id }) {
            selectedAccountID = accounts.first?.id
        }
    }

    func selectAccount(_ account: MailAccount) {
        selectedAccountID = account.id
        selectedFolderName = "INBOX"
        selectedMessageID = nil
        activeServerQuery = ""
        serverMatchCount = 0
        messages = []
        Task { await refreshCurrentFolder() }
    }

    func selectFolder(_ folderName: String) {
        selectedFolderName = folderName
        selectedMessageID = nil
        activeServerQuery = ""
        serverMatchCount = 0
        Task { await refreshCurrentFolder() }
    }

    func clearSearch() {
        searchText = ""
        if !activeServerQuery.isEmpty {
            activeServerQuery = ""
            serverMatchCount = 0
            Task { await refreshCurrentFolder() }
        }
    }

    func performServerSearch() async {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            clearSearch()
            return
        }
        guard let account = selectedAccount else { return }
        guard let password = store.password(for: account.id), !password.isEmpty else {
            errorMessage = MailClientError.missingPassword.localizedDescription
            return
        }

        isSearchingServer = true
        isLoadingList = true
        errorMessage = nil
        activeServerQuery = q
        statusText = "正在服务器搜索「\(q)」..."
        let targetFolder = selectedFolderName
        let limit = fetchLimit

        let client = IMAPClient()
        do {
            try await client.connectAndLogin(account: account, password: password)
            let result = try await client.searchMessages(account: account, folder: targetFolder, query: q, limit: limit)
            await client.logout()

            if selectedAccountID == account.id && selectedFolderName == targetFolder && activeServerQuery == q {
                messages = result.messages
                serverMatchCount = result.totalMatches
                statusText = "搜索「\(q)」· 匹配 \(serverMatchCount) 封（显示最新 \(messages.count) 封）"
                selectedMessageID = messages.first?.id
                if let first = messages.first {
                    await loadBodyIfNeeded(for: first)
                }
            }
        } catch {
            await client.logout()
            errorMessage = error.localizedDescription
            statusText = "搜索失败"
        }
        isSearchingServer = false
        isLoadingList = false
    }

    func refreshCurrentFolder() async {
        guard let account = selectedAccount else {
            statusText = "请先添加邮箱账号"
            return
        }
        guard let password = store.password(for: account.id), !password.isEmpty else {
            errorMessage = MailClientError.missingPassword.localizedDescription
            statusText = "缺少授权码/密码"
            return
        }

        isLoadingList = true
        errorMessage = nil
        statusText = "正在同步 \(account.email)..."
        let targetFolder = selectedFolderName

        let client = IMAPClient()
        do {
            try await client.connectAndLogin(account: account, password: password)
            if (foldersByAccount[account.id]?.count ?? 0) <= 1 {
                let folders = try await client.listFolders()
                foldersByAccount[account.id] = folders
            }
            let result = try await client.fetchRecentMessages(account: account, folder: targetFolder, limit: fetchLimit)
            await client.logout()

            if selectedAccountID == account.id && selectedFolderName == targetFolder {
                activeServerQuery = ""
                serverMatchCount = 0
                messages = result.messages
                totalExists = result.totalExists
                statusText = "已同步 · 共 \(totalExists) 封（显示最新 \(messages.count) 封）"
                if let currentID = selectedMessageID, messages.contains(where: { $0.id == currentID }) {
                    // keep selection
                } else {
                    selectedMessageID = messages.first?.id
                    if let first = messages.first {
                        await loadBodyIfNeeded(for: first)
                    }
                }
            }
        } catch {
            await client.logout()
            errorMessage = error.localizedDescription
            statusText = "同步失败"
        }
        isLoadingList = false
    }

    func loadBodyIfNeeded(for message: MailMessage) async {
        guard !message.isBodyLoaded,
              let account = accounts.first(where: { $0.id == message.accountID }),
              let password = store.password(for: account.id), !password.isEmpty else { return }

        isLoadingBody = true
        let client = IMAPClient()
        do {
            try await client.connectAndLogin(account: account, password: password)
            let body = try await client.fetchMessageBody(folder: message.folder, uid: message.uid)
            await client.logout()

            if let idx = messages.firstIndex(where: { $0.id == message.id }) {
                messages[idx].plainBody = body.plain
                messages[idx].htmlBody = body.html
                messages[idx].snippet = String(body.plain.replacingOccurrences(of: "\n", with: " ").prefix(120))
                messages[idx].isBodyLoaded = true
            }
        } catch {
            await client.logout()
            errorMessage = "读取正文失败：\(error.localizedDescription)"
        }
        isLoadingBody = false
    }

    func markAsRead(_ message: MailMessage) async {
        guard !message.isRead,
              let account = accounts.first(where: { $0.id == message.accountID }),
              let password = store.password(for: account.id), !password.isEmpty else { return }
        if let idx = messages.firstIndex(where: { $0.id == message.id }) {
            messages[idx].isRead = true
        }
        let client = IMAPClient()
        do {
            try await client.connectAndLogin(account: account, password: password)
            try await client.markRead(folder: message.folder, uid: message.uid)
            await client.logout()
        } catch {
            await client.logout()
        }
    }

    func openNewCompose() {
        composeDraft = ComposeDraft(fromAccountID: selectedAccountID ?? accounts.first?.id)
        showComposeSheet = true
    }

    func openReply(to message: MailMessage) {
        let subject = message.subject.lowercased().hasPrefix("re:") ? message.subject : "Re: \(message.subject)"
        let quoted = message.plainBody
            .components(separatedBy: "\n")
            .prefix(20)
            .map { "> \($0)" }
            .joined(separator: "\n")
        composeDraft = ComposeDraft(
            fromAccountID: message.accountID,
            to: message.senderEmail,
            cc: "",
            subject: subject,
            body: "\n\n---- 原始邮件 ----\n发件人：\(message.from)\n时间：\(message.dateString)\n\n\(quoted)"
        )
        showComposeSheet = true
    }

    func sendCompose() async -> Bool {
        guard let fromID = composeDraft.fromAccountID ?? selectedAccountID,
              let account = accounts.first(where: { $0.id == fromID }) else {
            errorMessage = "请选择发件账号。"
            return false
        }
        guard let password = store.password(for: account.id), !password.isEmpty else {
            errorMessage = MailClientError.missingPassword.localizedDescription
            return false
        }
        let toList = composeDraft.to
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "，" || $0 == "；" })
            .map(String.init)
        let ccList = composeDraft.cc
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "，" || $0 == "；" })
            .map(String.init)

        isSending = true
        errorMessage = nil
        statusText = "正在发送邮件..."
        let smtp = SMTPClient()
        do {
            try await smtp.sendMail(
                account: account,
                password: password,
                to: toList,
                cc: ccList,
                subject: composeDraft.subject.trimmingCharacters(in: .whitespacesAndNewlines),
                body: composeDraft.body
            )
            isSending = false
            statusText = "邮件已发送"
            showComposeSheet = false
            return true
        } catch {
            isSending = false
            errorMessage = "发送失败：\(error.localizedDescription)"
            statusText = "发送失败"
            return false
        }
    }

    func saveAccount(_ account: MailAccount, password: String) {
        var updated = accounts
        if let idx = updated.firstIndex(where: { $0.id == account.id }) {
            updated[idx] = account
        } else {
            updated.append(account)
        }
        do {
            try store.saveAccounts(updated)
            if !password.isEmpty {
                try store.savePassword(password, for: account.id)
            }
            accounts = updated
            if foldersByAccount[account.id] == nil {
                foldersByAccount[account.id] = MailFolder.defaultFolders()
            }
            selectedAccountID = account.id
            selectedFolderName = "INBOX"
            showAccountEditor = false
            editingAccount = nil
            Task { await refreshCurrentFolder() }
        } catch {
            errorMessage = "保存账号失败：\(error.localizedDescription)"
        }
    }

    func deleteAccount(_ account: MailAccount) {
        var updated = accounts
        updated.removeAll { $0.id == account.id }
        do {
            try store.saveAccounts(updated)
            try store.deletePassword(for: account.id)
            accounts = updated
            foldersByAccount.removeValue(forKey: account.id)
            if selectedAccountID == account.id {
                selectedAccountID = accounts.first?.id
                messages = []
                selectedMessageID = nil
            }
            showAccountEditor = false
            editingAccount = nil
        } catch {
            errorMessage = "删除账号失败：\(error.localizedDescription)"
        }
    }

    func storedPassword(for accountID: UUID) -> String {
        store.password(for: accountID) ?? ""
    }

    func exportConfigData(includePasswords: Bool, includeSettings: Bool) throws -> Data {
        try ConfigTransferService.exportBundle(
            accounts: accounts,
            credentials: store.loadCredentials(),
            includePasswords: includePasswords,
            includeSettings: includeSettings,
            defaultPlainText: defaultPlainText,
            fetchLimit: fetchLimit
        )
    }

    func importConfig(from url: URL) throws -> ConfigImportSummary {
        let parsed = try ConfigTransferService.parseImportFile(at: url)
        var updatedAccounts = accounts
        var added = 0
        var updated = 0
        var skipped = 0

        for item in parsed.accounts {
            let normalizedEmail = item.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let existingIdx = updatedAccounts.firstIndex(where: { $0.email.lowercased() == normalizedEmail }) {
                let existing = updatedAccounts[existingIdx]
                guard let resolved = ConfigTransferService.resolveAccount(from: item, existingID: existing.id) else {
                    skipped += 1
                    continue
                }
                updatedAccounts[existingIdx] = resolved
                if let pw = item.password, !pw.isEmpty {
                    try store.savePassword(pw, for: resolved.id)
                }
                updated += 1
            } else {
                guard let resolved = ConfigTransferService.resolveAccount(from: item, existingID: nil) else {
                    skipped += 1
                    continue
                }
                updatedAccounts.append(resolved)
                if let pw = item.password, !pw.isEmpty {
                    try store.savePassword(pw, for: resolved.id)
                }
                if foldersByAccount[resolved.id] == nil {
                    foldersByAccount[resolved.id] = MailFolder.defaultFolders()
                }
                added += 1
            }
        }

        try store.saveAccounts(updatedAccounts)
        accounts = updatedAccounts

        var appliedSettings = false
        if let s = parsed.settings {
            if let pt = s.defaultPlainText {
                defaultPlainText = pt
                appliedSettings = true
            }
            if let limit = s.fetchLimit, limit > 0 {
                fetchLimit = limit
                appliedSettings = true
            }
        }

        if selectedAccountID == nil, let first = accounts.first {
            selectedAccountID = first.id
            Task { await refreshCurrentFolder() }
        }

        return ConfigImportSummary(
            added: added,
            updated: updated,
            skipped: skipped,
            appliedSettings: appliedSettings
        )
    }
}
