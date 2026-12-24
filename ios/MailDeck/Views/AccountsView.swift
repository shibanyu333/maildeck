import SwiftUI

struct AccountsView: View {
    @ObservedObject var vm: MailViewModel
    @State private var editingAccount: MailAccount?
    @State private var showAdd = false

    var body: some View {
        NavigationStack {
            List {
                if vm.accounts.isEmpty {
                    ContentUnavailableView {
                        Label("尚未添加邮箱", systemImage: "person.crop.circle.badge.plus")
                    } description: {
                        Text("点击右上角 + 添加 QQ、163、Gmail、飞书、阿里企业邮或自定义 SMTP/IMAP。")
                    }
                } else {
                    ForEach(vm.accounts) { acc in
                        Button {
                            editingAccount = acc
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "envelope.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(acc.id == vm.selectedAccountID ? .blue : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(acc.effectiveDisplayName)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(acc.email)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text("\(acc.provider.displayName) · IMAP \(acc.imapPort) / SMTP \(acc.smtpPort)")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("邮箱账号")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showAdd = true } label: { Image(systemName: "plus") }
                }
            }
            .sheet(isPresented: $showAdd) {
                AccountEditorSheet(vm: vm, existing: nil)
            }
            .sheet(item: $editingAccount) { acc in
                AccountEditorSheet(vm: vm, existing: acc)
            }
        }
    }
}

struct AccountEditorSheet: View {
    @ObservedObject var vm: MailViewModel
    @Environment(\.dismiss) private var dismiss
    let existing: MailAccount?

    @State private var preset: MailProviderPreset = .qq
    @State private var email = ""
    @State private var displayName = ""
    @State private var password = ""
    @State private var imapHost = MailProviderPreset.qq.imapHost
    @State private var imapPort = "993"
    @State private var smtpHost = MailProviderPreset.qq.smtpHost
    @State private var smtpPort = "465"
    @State private var smtpSecurity: SecurityMode = .ssl

    @State private var isTesting = false
    @State private var testStatus: (ok: Bool, text: String)?

    var body: some View {
        NavigationStack {
            Form {
                Section("邮箱服务商") {
                    Picker("预设", selection: $preset) {
                        ForEach(MailProviderPreset.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    .onChange(of: preset) { _, p in
                        if p != .custom {
                            imapHost = p.imapHost
                            imapPort = String(p.imapPort)
                            smtpHost = p.smtpHost
                            smtpPort = String(p.smtpPort)
                            smtpSecurity = p.smtpSecurity
                        }
                    }
                    Text(preset.authHint).font(.caption).foregroundStyle(.secondary)
                }

                Section("账号信息") {
                    TextField("邮箱地址", text: $email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("发件人名称（可选）", text: $displayName)
                    SecureField("授权码 / 密码", text: $password)
                }

                Section("服务器参数") {
                    TextField("IMAP 服务器", text: $imapHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("IMAP 端口", text: $imapPort)
                        .keyboardType(.numberPad)
                    TextField("SMTP 服务器", text: $smtpHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("SMTP 端口", text: $smtpPort)
                        .keyboardType(.numberPad)
                    Picker("SMTP 加密", selection: $smtpSecurity) {
                        ForEach(SecurityMode.allCases) { s in Text(s.displayName).tag(s) }
                    }
                }

                Section {
                    Button {
                        Task { await testConnection() }
                    } label: {
                        HStack {
                            Text("测试 IMAP / SMTP 连接")
                            Spacer()
                            if isTesting { ProgressView() }
                        }
                    }
                    .disabled(isTesting || email.trimmingCharacters(in: .whitespaces).isEmpty)

                    if let testStatus {
                        Text(testStatus.text)
                            .font(.caption)
                            .foregroundStyle(testStatus.ok ? .blue : .red)
                    }
                }

                if let existing {
                    Section {
                        Button("删除账号", role: .destructive) {
                            vm.deleteAccount(existing)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "添加账号" : "编辑账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        let acc = buildAccount()
                        vm.saveAccount(acc, password: password)
                        dismiss()
                    }
                    .bold()
                    .disabled(email.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                if let existing {
                    preset = existing.provider
                    email = existing.email
                    displayName = existing.displayName
                    password = vm.storedPassword(for: existing.id)
                    imapHost = existing.imapHost
                    imapPort = String(existing.imapPort)
                    smtpHost = existing.smtpHost
                    smtpPort = String(existing.smtpPort)
                    smtpSecurity = existing.smtpSecurity
                }
            }
        }
    }

    private func buildAccount() -> MailAccount {
        MailAccount(
            id: existing?.id ?? UUID().uuidString.uppercased(),
            email: email.trimmingCharacters(in: .whitespacesAndNewlines),
            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            provider: preset,
            imapHost: imapHost.trimmingCharacters(in: .whitespacesAndNewlines),
            imapPort: Int(imapPort) ?? 993,
            imapSecurity: .ssl,
            smtpHost: smtpHost.trimmingCharacters(in: .whitespacesAndNewlines),
            smtpPort: Int(smtpPort) ?? 465,
            smtpSecurity: smtpSecurity,
            username: nil
        )
    }

    private func testConnection() async {
        let acc = buildAccount()
        let pw = password.isEmpty ? vm.storedPassword(for: acc.id) : password
        guard !pw.isEmpty else { testStatus = (false, "请先填写授权码或密码。"); return }
        isTesting = true
        defer { isTesting = false }
        var notes: [String] = []
        var imapOK = false, smtpOK = false
        let imap = IMAPClient()
        do {
            try await imap.connectAndLogin(account: acc, password: pw)
            await imap.logout()
            imapOK = true
            notes.append("IMAP 登录成功")
        } catch {
            await imap.logout()
            notes.append("IMAP 失败：\(error.localizedDescription)")
        }
        let smtp = SMTPClient()
        do {
            try await smtp.testLogin(account: acc, password: pw)
            smtpOK = true
            notes.append("SMTP 认证成功")
        } catch {
            notes.append("SMTP 失败：\(error.localizedDescription)")
        }
        testStatus = (imapOK && smtpOK, notes.joined(separator: "\n"))
    }
}
